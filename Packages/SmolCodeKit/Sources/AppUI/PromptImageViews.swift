import AppCore
import AppKit
import ImageIO
import QuickLook
import ReadModel
import SwiftUI
import UniformTypeIdentifiers

// Images in prompts: pasted, dropped or picked into the composer, sent as `image` blocks, shown as thumbnails
// above the prompt; and images in tool results, shown in the step's result (cli-facts, "Images in prompts";
// ADR 0170).

/// An image a row or the composer shows: a small thumbnail, the full image fetched on demand (from the
/// transcript line, read again, or the bytes the composer holds). A tool result's images come without a
/// thumbnail: one is made when the step is first opened (`PromptImageStrip`).
struct ShownImage: Sendable, Equatable, Identifiable {
    enum Source: Sendable {
        /// Image `index` of the prompt line at `offset` in the transcript `file`.
        case line(file: URL, offset: ByteOffset, index: Int)
        /// Image `index` in the result of tool call `toolUseID`, in the line at `offset`.
        case toolResult(file: URL, offset: ByteOffset, toolUseID: String, index: Int)
        /// An image not in a transcript yet (waiting in the composer, or just sent).
        case image(PromptImage)
    }
    var id: String
    var thumbnail: Data?
    var source: Source

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// The full image, for Quick Look.
    nonisolated func full() -> PromptImage? {
        switch source {
        case .image(let image): image
        case .line(let file, let offset, let index):
            PromptImages.read(TranscriptFileReader(fileURL: file), at: offset).dropFirst(index).first
        case .toolResult(let file, let offset, let toolUseID, let index):
            PromptImages.read(TranscriptFileReader(fileURL: file), at: offset, toolUseID: toolUseID).dropFirst(index).first
        }
    }

    /// The full images of a prompt, to send again (an edit, a rewind, a fork; ADR 0182): each line is read once.
    /// Fewer than asked for when some can't be read.
    @concurrent nonisolated static func originals(of images: [ShownImage]) async -> [PromptImage] {
        var lines: [String: [PromptImage]] = [:]
        return images.compactMap { shown in
            guard case .line(let file, let offset, let index) = shown.source else { return shown.full() }
            let key = "\(file.path)#\(offset)"
            if lines[key] == nil { lines[key] = PromptImages.read(TranscriptFileReader(fileURL: file), at: offset) }
            return lines[key]?.dropFirst(index).first
        }
    }

    /// The images of a tool result, without thumbnails: nothing is read until the step is opened.
    nonisolated static func ofToolResult(file: URL, offset: ByteOffset, toolUseID: String, count: Int) -> [ShownImage] {
        (0..<count).map { i in
            ShownImage(id: "\(file.path)#\(offset)#\(toolUseID)#\(i)", thumbnail: nil,
                       source: .toolResult(file: file, offset: offset, toolUseID: toolUseID, index: i))
        }
    }

    /// Thumbnails for images that have none, by id: each line is read once for all of its images.
    nonisolated static func thumbnails(for images: [ShownImage]) -> [String: Data] {
        var out: [String: Data] = [:]
        var lines: [String: [PromptImage]] = [:]
        for shown in images where shown.thumbnail == nil {
            let image: PromptImage?
            switch shown.source {
            case .toolResult(let file, let offset, let toolUseID, let index):
                let key = "\(file.path)#\(offset)#\(toolUseID)"
                if lines[key] == nil {
                    lines[key] = PromptImages.read(TranscriptFileReader(fileURL: file), at: offset, toolUseID: toolUseID)
                }
                image = lines[key]?.dropFirst(index).first
            default: image = shown.full()
            }
            if let image, let thumb = ImageFiles.thumbnail(image.data) { out[shown.id] = thumb }
        }
        return out
    }

    nonisolated static func make(_ image: PromptImage, id: String, source: Source) -> ShownImage? {
        ImageFiles.thumbnail(image.data).map { ShownImage(id: id, thumbnail: $0, source: source) }
    }

    nonisolated static func pending(_ image: PromptImage) -> ShownImage? {
        make(image, id: image.id.uuidString, source: .image(image))
    }

    /// The images of a prompt line, as thumbnails (decoding a row, off the main thread).
    nonisolated static func ofLine(_ reader: TranscriptFileReader, at offset: ByteOffset) -> [ShownImage] {
        PromptImages.read(reader, at: offset).enumerated().compactMap { i, image in
            make(image, id: "\(reader.fileURL.path)#\(offset)#\(i)", source: .line(file: reader.fileURL, offset: offset, index: i))
        }
    }
}

/// Turning files, pasteboard data and image bytes into images Claude can take, and thumbnails of them.
enum ImageFiles {
    /// The API's limit is 5 MB of base64 per image (3.75 MB of bytes) and 8000 px a side; past either the
    /// image is scaled to `scaledEdge` and encoded again.
    static let maxBytes = 3_750_000
    static let maxEdge = 8000
    static let scaledEdge = 2048
    /// Thumbnails are drawn at most this many pixels a side (the 96 pt thumbnail on a Retina screen, and some).
    static let thumbnailPixels = 256

    /// An image file's contents ready to send, or nil when it isn't an image ImageIO can read.
    static func image(fileAt url: URL) -> PromptImage? {
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              let data = try? Data(contentsOf: url) else { return nil }
        return image(data: data)
    }

    /// Whether a file looks like an image by its extension (the + button sends those as images).
    static func isImageFile(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    /// Image bytes in any format ImageIO reads, as PNG, JPEG, GIF or WebP within the API's limits.
    static func image(data: Data) -> PromptImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let typeID = CGImageSourceGetType(source) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let mediaType = UTType(typeID)?.preferredMIMEType
        if let mediaType, PromptImage.mediaTypes.contains(mediaType), data.count <= maxBytes, max(width, height) <= maxEdge {
            return PromptImage(mediaType: mediaType, data: data)
        }
        // Another format (TIFF and HEIC from screenshots and Photos), too big, or too large: scaled and encoded again.
        let edge = min(max(width, height), scaledEdge)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(edge, 1)]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let opaque = [CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
        if !opaque, let png = encode(cg, as: .png), png.count <= maxBytes { return PromptImage(mediaType: "image/png", data: png) }
        return encode(cg, as: .jpeg, quality: 0.85).map { PromptImage(mediaType: "image/jpeg", data: $0) }
    }

    private static let imageDataTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    /// What a paste or drop brings as images: image files (all of its files must be images; otherwise their
    /// paths go in as text), or image data with no text beside it (a screenshot, an image copied in a browser;
    /// text copied from a rich document often carries a picture of itself, and stays text).
    @MainActor private static func imageSource(_ pasteboard: NSPasteboard) -> (urls: [URL], dataType: NSPasteboard.PasteboardType?)? {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls.allSatisfy(isImageFile) ? (urls, nil) : nil
        }
        guard pasteboard.availableType(from: [.string]) == nil,
              let type = pasteboard.availableType(from: imageDataTypes) else { return nil }
        return ([], type)
    }

    /// Whether a paste or drop would bring images, without reading them.
    @MainActor static func hasImages(_ pasteboard: NSPasteboard) -> Bool { imageSource(pasteboard) != nil }

    /// The images a paste or drop brings (`hasImages`). Empty when it brings none, or none could be read.
    @MainActor static func images(from pasteboard: NSPasteboard) -> [PromptImage] {
        guard let (urls, type) = imageSource(pasteboard) else { return [] }
        if let type { return pasteboard.data(forType: type).flatMap(image(data:)).map { [$0] } ?? [] }
        return urls.compactMap(image(fileAt:))
    }

    static func thumbnail(_ data: Data) -> Data? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(cg, as: .png)
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double? = nil) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        let props: [CFString: Any] = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] } ?? [:]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// A temporary file of `image` for Quick Look. Never under `~/.claude`.
    static func temporaryFile(_ image: PromptImage, name: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: "prompt-images", directoryHint: .isDirectory)
        let ext = UTType(mimeType: image.mediaType)?.preferredFilenameExtension ?? "png"
        let url = folder.appending(path: name + "." + ext)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.data.write(to: url, options: .atomic)
            return url
        } catch { return nil }
    }
}

/// Thumbnails decoded once per image, not per redraw; tool results' thumbnails live only here.
@MainActor private enum ThumbnailCache {
    static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        return c
    }()
    static func image(_ shown: ShownImage) -> NSImage? {
        if let hit = cache.object(forKey: shown.id as NSString) { return hit }
        guard let data = shown.thumbnail, let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: shown.id as NSString)
        return image
    }
    static func store(_ thumbnails: [String: Data]) {
        for (id, data) in thumbnails { if let image = NSImage(data: data) { cache.setObject(image, forKey: id as NSString) } }
    }
}

/// A prompt's images as a row of square thumbnails, wrapping, trailing (sent) or leading (in the composer). A
/// click opens the image in Quick Look; `onRemove` adds a × to each (the composer).
struct PromptImageStrip: View {
    let images: [ShownImage]
    var alignment: HorizontalAlignment = .trailing
    var onRemove: ((ShownImage) -> Void)? = nil
    @Environment(\.theme) private var theme
    @State private var preview: URL?
    /// Bumped once missing thumbnails are made, to draw them.
    @State private var loaded = 0

    var body: some View {
        WrapLayout(spacing: theme.spacing.s, trailing: alignment == .trailing) {
            ForEach(Array(images.enumerated()), id: \.element.id) { i, shown in
                thumbnail(shown, number: i + 1)
            }
        }
        .id(loaded)
        .quickLookPreview($preview)
        .task(id: images.map(\.id)) {
            let missing = images.filter { ThumbnailCache.image($0) == nil }
            guard !missing.isEmpty else { return }
            let made = await Task.detached(priority: .userInitiated) { ShownImage.thumbnails(for: missing) }.value
            ThumbnailCache.store(made)
            loaded += 1
        }
    }

    private func thumbnail(_ shown: ShownImage, number: Int) -> some View {
        let side = theme.controls.imageThumbnail
        return Button { open(shown, number: number) } label: {
            Group {
                if let image = ThumbnailCache.image(shown) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo").foregroundStyle(.textSecondary)
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: theme.radius.medium, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: theme.radius.medium, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if let onRemove {
                Button { onRemove(shown) } label: {
                    Image(systemName: "xmark").font(.ui(size: theme.type.uiSmall, weight: .bold))
                        .frame(width: theme.controls.icon, height: theme.controls.icon)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(theme.spacing.xs)
                .help("Don't send this image").accessibilityLabel("Remove image \(number)")
            }
        }
        .help("Show image \(number)")
        .accessibilityLabel("Image \(number)")
    }

    private func open(_ shown: ShownImage, number: Int) {
        let id = shown.id
        Task.detached(priority: .userInitiated) {
            guard let image = shown.full() else { return }
            let name = String(id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.suffix(24)) + "-\(number)"
            let url = ImageFiles.temporaryFile(image, name: name)
            await MainActor.run { preview = url }
        }
    }
}

/// Lays its views out in rows, wrapping at the proposed width; rows hug the trailing edge when `trailing`.
struct WrapLayout: Layout {
    var spacing: CGFloat
    var trailing = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = self.rows(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = trailing ? bounds.maxX - row.width : bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !row.items.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}

extension AppModel {
    /// The selected Session's images waiting in the composer.
    var pendingImages: [ShownImage] {
        selectedSessionID.flatMap { composerImages[$0] } ?? []
    }

    /// Images pasted, dropped or picked: they wait in the composer and go with the next message.
    func attachImages(_ images: [PromptImage]) {
        guard let id = selectedSessionID else { return }
        let shown = images.compactMap(ShownImage.pending)
        if shown.count < images.count { processStatus = "Couldn't read an image." }
        guard !shown.isEmpty else { return }
        composerImages[id, default: []] += shown
    }

    /// A prompt's images go back to the composer of `id` with its text (a rewind, a fork from your message; ADR 0182).
    /// One already waiting there isn't added again: a rewind undone and made again.
    func bringBackImages(_ images: [ShownImage], to id: SessionID) async {
        guard !images.isEmpty else { return }
        let originals = await ShownImage.originals(of: images)
        if originals.count < images.count { processStatus = "Couldn't read an image of the message." }
        let waiting = (composerImages[id] ?? []).compactMap { if case .image(let image) = $0.source { image.data } else { nil } }
        let shown = originals.filter { !waiting.contains($0.data) }.compactMap(ShownImage.pending)
        if !shown.isEmpty { composerImages[id, default: []] += shown }
    }

    func removeImage(_ image: ShownImage.ID) {
        guard let id = selectedSessionID, var list = composerImages[id] else { return }
        list.removeAll { $0.id == image }
        composerImages[id] = list.isEmpty ? nil : list
    }

    /// The waiting images, for the message being sent; they leave the composer.
    func takingImages() -> [PromptImage] {
        guard let id = selectedSessionID, let list = composerImages[id] else { return [] }
        composerImages[id] = nil
        return list.compactMap { if case .image(let image) = $0.source { image } else { nil } }
    }
}
