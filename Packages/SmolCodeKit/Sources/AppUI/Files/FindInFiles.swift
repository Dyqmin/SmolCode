import Files
import Highlighting
import SwiftUI

/// Asks for the Find in Files dialog over a folder (the selected Session's).
struct FindInFilesRequest: Identifiable, Equatable {
    var folder: URL
    var id: URL { folder }
}

/// The state of one Find in Files dialog (ADR 0118): the query and its options, the matching lines (sorted by
/// path, then line) as ripgrep streams them in, the highlighted one, and the preview of its file.
@MainActor @Observable
final class FindInFilesModel {
    let folder: URL
    var text: String { didSet { if text != oldValue { search() } } }
    var caseSensitive: Bool { didSet { option(caseSensitive, "findInFilesCase") } }
    var wholeWord: Bool { didSet { option(wholeWord, "findInFilesWord") } }
    var regex: Bool { didSet { option(regex, "findInFilesRegex") } }

    private(set) var matches: [ContentMatch] = []
    private(set) var fileCount = 0
    private(set) var searching = false
    /// It stopped at `ContentSearch.matchLimit`.
    private(set) var limited = false
    /// ripgrep's error (a bad pattern), or that it isn't installed.
    private(set) var error: String?
    var highlighted: String? { didSet { loadPreview() } }
    /// The highlighted match's file, read and highlighted for the preview.
    private(set) var preview: Preview?

    struct Preview: Equatable {
        var path: String
        var content: FileContent
        var spans: PackedSpans?
        var version: Int
    }

    /// The last query, for the next time the dialog opens in this run.
    private static var lastText = ""

    @ObservationIgnored private let ripgrep = ContentSearch.ripgrep()
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    /// The user moved the highlight: new matches arriving don't move it back to the first.
    @ObservationIgnored private var moved = false
    @ObservationIgnored private var previewVersion = 0

    init(folder: URL) {
        self.folder = folder
        text = Self.lastText
        let defaults = UserDefaults.standard
        caseSensitive = defaults.bool(forKey: "findInFilesCase")
        wholeWord = defaults.bool(forKey: "findInFilesWord")
        regex = defaults.bool(forKey: "findInFilesRegex")
        search()
    }

    private func option(_ value: Bool, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        search()
    }

    var query: ContentQuery { ContentQuery(text: text, caseSensitive: caseSensitive, wholeWord: wholeWord, regex: regex) }

    var highlightedMatch: ContentMatch? { highlighted.flatMap { id in matches.first { $0.id == id } } }

    /// Starts a new search after a short pause in typing; the previous one's process is stopped.
    private func search() {
        searchTask?.cancel()
        Self.lastText = text
        moved = false
        guard !text.isEmpty else {
            matches = []; fileCount = 0; searching = false; limited = false; error = nil
            highlighted = nil
            return
        }
        guard let ripgrep else {
            matches = []; fileCount = 0; searching = false
            error = "ripgrep isn't installed. Install it with Homebrew: brew install ripgrep"
            return
        }
        searching = true
        let query = query, folder = folder
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            var found: [ContentMatch] = []
            var failure: String?
            do {
                for try await batch in ContentSearch.run(query, in: folder, ripgrep: ripgrep) {
                    guard !Task.isCancelled else { return }
                    found += batch
                    found.sort { $0.path != $1.path ? $0.path < $1.path : $0.line < $1.line }
                    self?.show(found, final: false)
                }
            } catch {
                failure = (error as? ContentSearch.Failure)?.message ?? error.localizedDescription
            }
            guard !Task.isCancelled, let self else { return }
            self.show(found, final: true)
            self.error = failure
            self.limited = found.count >= ContentSearch.matchLimit
        }
    }

    private func show(_ found: [ContentMatch], final: Bool) {
        matches = found
        fileCount = Set(found.map(\.path)).count
        searching = !final
        error = nil
        if !moved || highlighted.map({ id in !found.contains { $0.id == id } }) ?? true {
            if highlighted != found.first?.id { highlighted = found.first?.id }
        }
    }

    func move(_ delta: Int) {
        guard !matches.isEmpty else { return }
        let i = matches.firstIndex { $0.id == highlighted } ?? 0
        moved = true
        highlighted = matches[max(0, min(matches.count - 1, i + delta))].id
    }

    func choose(_ id: String) {
        moved = true
        highlighted = id
    }

    /// The marks for the preview: every match in the shown file, the highlighted one stronger.
    var previewMarks: [TextMark] {
        guard let preview, let current = highlightedMatch, current.path == preview.path else { return [] }
        return matches.filter { $0.path == preview.path }.flatMap { m in
            m.ranges.map { TextMark(line: m.line, range: $0, current: m.id == current.id) }
        }
    }

    /// Reads the highlighted match's file (unless it's the one shown), then highlights it; arrowing quickly
    /// through other files doesn't read each one.
    private func loadPreview() {
        guard let match = highlightedMatch else {
            previewTask?.cancel()
            if highlighted == nil { preview = nil }
            return
        }
        guard preview?.path != match.path else { return }
        previewTask?.cancel()
        let path = match.path, url = folder.appending(path: match.path)
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let content = await Task.detached(priority: .userInitiated) { FileContent.read(url) }.value
            guard !Task.isCancelled, let self else { return }
            self.previewVersion += 1
            let version = self.previewVersion
            self.preview = Preview(path: path, content: content, version: version)
            guard case .text(let text) = content, let language = CodeLanguage(path: path) else { return }
            let spans = await Task.detached(priority: .utility) { Highlighter.shared.packedSpans(for: text, language: language) }.value
            guard !Task.isCancelled, self.preview?.version == version else { return }
            self.preview?.spans = spans
        }
    }

    func stop() {
        searchTask?.cancel()
        previewTask?.cancel()
    }

    /// "1,204 matches in 87 files", "2,000+ matches in 300+ files".
    var summary: String {
        if matches.isEmpty { return searching ? "Searching…" : text.isEmpty ? "" : "No matches" }
        let more = limited ? "+" : ""
        let m = matches.count == 1 ? "match" : "matches", f = fileCount == 1 ? "file" : "files"
        return "\(matches.count.formatted())\(more) \(m) in \(fileCount.formatted())\(more) \(f)"
    }
}

extension AppModel {
    /// Find in Files over the selected Session's folder (⌘⇧F).
    func findInFiles() {
        guard let folder = selectedSessionFolder else { return }
        findInFilesRequest = FindInFilesRequest(folder: folder)
    }

    /// Opens a match's file in the Files panel at its line, and closes the dialog.
    func openMatch(_ match: ContentMatch) {
        findInFilesRequest = nil
        showFile(match.path, line: match.line)
    }

    /// Opens `path` in the Files tab and scrolls to `line`, if given.
    func showFile(_ path: String, line: Int? = nil) {
        showFilesPanel()
        if let line { files.show(path, line: line) } else { files.show(path) }
    }

    /// Shows a line that a comment or attached code is about: in its diff when Changes is showing that file, else in Files.
    func showCode(_ path: String, line: Int) {
        if changesPanelOpen, changedFiles.selected?.path == path { changedFiles.show(path, line: line) } else { showFile(path, line: line) }
    }
}

/// The Find in Files dialog (ADR 0118): the field with its options, the matching lines, and the highlighted
/// one's file below, scrolled to it with the matches washed. ↵ opens it in the Files panel.
struct FindInFilesView: View {
    @State var find: FindInFilesModel
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            list.frame(height: 250)
            Hairline()
            previewHeader
            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            Hairline()
            footer
        }
        .frame(width: 980, height: 680)
        .onAppear { fieldFocused = true }
        .onDisappear { find.stop() }
    }

    private var header: some View {
        SearchDialogBar {
            TextField("Find in \(find.folder.lastPathComponent)", text: $find.text)
                .textFieldStyle(.plain)
                .font(.uiMono(size: theme.type.ui))
                .focused($fieldFocused)
                .onKeyPress(.downArrow) { find.move(1); return .handled }
                .onKeyPress(.upArrow) { find.move(-1); return .handled }
                .onKeyPress(.pageDown) { find.move(10); return .handled }
                .onKeyPress(.pageUp) { find.move(-10); return .handled }
                .onKeyPress(.escape) { model.findInFilesRequest = nil; return .handled }
                .onKeyPress(.return, phases: .down) { _ in
                    guard let match = find.highlightedMatch else { return .ignored }
                    model.openMatch(match)
                    return .handled
                }
        } trailing: {
            if find.searching { ProgressView().controlSize(.small) }
            Text(find.summary).font(.ui(size: theme.type.uiCaption)).monospacedDigit().foregroundStyle(.textTertiary).lineLimit(1)
            HStack(spacing: theme.spacing.xxs) {
                toggle("Aa", "Match Case", "c", $find.caseSensitive)
                toggle("W", "Words", "w", $find.wholeWord)
                toggle(".*", "Regex", "x", $find.regex)
            }
        }
    }

    /// An option as a small chrome button, tinted while on; ⌥⌘ and its key toggle it.
    private func toggle(_ label: String, _ name: String, _ key: Character, _ value: Binding<Bool>) -> some View {
        Button { value.wrappedValue.toggle() } label: {
            Text(label).font(.uiMono(size: theme.type.uiSmall, weight: .semibold)).frame(minWidth: 18)
        }
        .buttonStyle(.chrome(on: value.wrappedValue))
        .keyboardShortcut(KeyEquivalent(key), modifiers: [.command, .option])
        .help("\(name) (⌥⌘\(String(key).uppercased()))")
        .accessibilityLabel(name)
        .accessibilityAddTraits(value.wrappedValue ? .isSelected : [])
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(find.matches) { match in
                        MatchRow(match: match, highlighted: match.id == find.highlighted, folder: find.folder)
                            .id(match.id)
                            .onTapGesture(count: 2) { model.openMatch(match) }
                            .simultaneousGesture(TapGesture().onEnded { find.choose(match.id) })
                    }
                }
                .padding(theme.spacing.s)
            }
            .overlay {
                if let error = find.error {
                    ContentUnavailableView("Can't search", systemImage: "exclamationmark.triangle", description: Text(error))
                } else if find.matches.isEmpty, !find.searching {
                    ContentUnavailableView(find.text.isEmpty ? "Type to search the files" : "No matches",
                                           systemImage: "text.magnifyingglass")
                }
            }
            .onChange(of: find.highlighted) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    @ViewBuilder private var previewHeader: some View {
        if let match = find.highlightedMatch {
            HStack(spacing: theme.spacing.s) {
                Text((match.path as NSString).lastPathComponent).font(.uiMono(size: theme.type.uiSmall, weight: .medium))
                Text((match.path as NSString).deletingLastPathComponent)
                    .font(.uiMono(size: theme.type.uiSmall)).foregroundStyle(.textTertiary).lineLimit(1).truncationMode(.head)
                Spacer(minLength: theme.spacing.m)
                Button { model.openMatch(match) } label: {
                    HStack(spacing: theme.spacing.s) { Text("Open"); Text("↵").opacity(0.6) }
                }
                .buttonStyle(.wash)
                .help("Open in the Files panel at line \(match.line) (↵)")
            }
            .padding(.horizontal, theme.spacing.l).padding(.vertical, theme.spacing.s)
        }
    }

    @ViewBuilder private var preview: some View {
        if let preview = find.preview, let match = find.highlightedMatch, preview.path == match.path {
            switch preview.content {
            case .text(let text):
                CodeTextView(id: preview.path, version: preview.version, text: text, spans: preview.spans,
                             reveal: (match.line, match.line), marks: find.previewMarks)
            case .binary:
                ContentUnavailableView("Binary file", systemImage: "doc")
            case .tooLarge:
                ContentUnavailableView("Too large to show", systemImage: "doc")
            case .unreadable(let message):
                ContentUnavailableView("Can't read this file", systemImage: "exclamationmark.triangle", description: Text(message))
            }
        } else {
            Color.clear
        }
    }

    private var footer: some View {
        HStack(spacing: theme.spacing.xs) {
            Text((find.folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.head)
            Spacer()
            KeyCap("↑↓"); Text("browse ·")
            KeyCap("↵"); Text("open in Files ·")
            KeyCap("esc"); Text("close")
        }
        .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
        .padding(.horizontal, theme.spacing.xl).padding(.vertical, theme.spacing.m)
    }
}

/// A matching line: its text with the matches washed (leading whitespace dropped), and the file and line number
/// on the trailing side.
struct MatchRow: View {
    let match: ContentMatch
    let highlighted: Bool
    /// The searched folder, to read a Markdown match's file for the fenced block around it.
    let folder: URL
    @Environment(\.theme) private var theme
    /// The line's syntax colours, highlighted off the main thread once the row shows (only visible rows exist).
    @State private var spans: [HighlightSpan] = []

    var body: some View {
        HStack(spacing: theme.spacing.l) {
            Text(Self.attributed(match, spans: spans)).font(.uiMono(size: theme.type.uiSmall)).lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("\(Self.shortPath(match.path)) \(match.line)")
                .font(.ui(size: theme.type.uiCaption)).monospacedDigit().foregroundStyle(.textSecondary).lineLimit(1)
                .truncationMode(.head)
                .layoutPriority(1)
        }
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
            .fill(highlighted ? AnyShapeStyle(Color.primary.opacity(0.1)) : AnyShapeStyle(.clear)))
        .contentShape(Rectangle())
        .help(match.path)
        .task(id: match.id) {
            guard let language = CodeLanguage(path: match.path) else { return }
            let (text, line, url) = (match.text, match.line, folder.appending(path: match.path))
            spans = await Task.detached(priority: .utility) {
                // A line of Markdown is plain on its own; code in a fenced block takes the block's language.
                var language = language
                if language.isMarkdown, case .text(let file) = FileContent.read(url),
                   let fenced = CodeLanguage.fenced(line: line, in: file) { language = fenced }
                return Highlighter.shared.spans(for: text, language: language)
            }.value
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    /// "app/…/routing.provider.ts": the first folder and the file name, like JetBrains' list.
    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/")
        guard parts.count > 2 else { return path }
        return "\(parts[0])/…/\(parts[parts.count - 1])"
    }

    /// The row's text: the line from its first non-blank character (a long one from a little before its first
    /// match, after "…"), in its syntax colours (`spans`, over the line's text), every match washed in the text colour.
    static func attributed(_ match: ContentMatch, spans: [HighlightSpan] = []) -> AttributedString {
        let text = match.text as NSString
        var start = 0
        while start < text.length, let s = UnicodeScalar(text.character(at: start)), CharacterSet.whitespaces.contains(s) {
            start += 1
        }
        let blank = start
        if let first = match.ranges.first.map({ $0.lowerBound - match.textOffset }), first - start > 80 { start = first - 30 }
        let prefix = start > blank || match.textOffset > 0 ? "…" : ""
        let shown = prefix + text.substring(from: start)
        var out = AttributedString(shown)
        let shift = (prefix as NSString).length - start
        // Offsets in the line's text → a range of `out`.
        func slice(_ lower: Int, _ upper: Int) -> Range<AttributedString.Index>? {
            let l = max(lower, start) + shift, u = min(upper, text.length) + shift
            guard l < u, let r = Range(NSRange(location: l, length: u - l), in: shown),
                  let a = AttributedString.Index(r.lowerBound, within: out),
                  let b = AttributedString.Index(r.upperBound, within: out) else { return nil }
            return a..<b
        }
        for span in spans {
            guard let color = SyntaxPalette.color(for: span.name, scope: .code), let r = slice(span.range.location, NSMaxRange(span.range)) else { continue }
            out[r].foregroundColor = color
        }
        for range in match.ranges {
            guard let r = slice(range.lowerBound - match.textOffset, range.upperBound - match.textOffset) else { continue }
            out[r].backgroundColor = Color(nsColor: .findHighlightColor).opacity(0.45)
            out[r].foregroundColor = .primary  // a syntax colour on the wash can be unreadable (a string's red)
        }
        return out
    }
}
