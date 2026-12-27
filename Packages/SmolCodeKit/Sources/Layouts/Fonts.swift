import AppKit
import CoreText
import SwiftUI
import os

/// Font families (ADR 0089). "system" is SF Pro, "system-mono" SF Mono; any other value is a family name,
/// bundled (Geist, Geist Mono, JetBrains Mono) or installed. A family that can't be found falls back to the system font, so a
/// typo in a theme file shows as the default look instead of breaking text.
public struct FontTokens: Sendable, Codable, Equatable {
    /// App chrome: sidebar, header, popovers, composer, buttons.
    public var chrome = "Geist"
    /// Monospaced text in chrome: paths, branches, commands in cards, diff lines, key caps.
    public var chromeMono = "JetBrains Mono"  // ADR 0120
    /// Replies and prompts in the transcript. Kept on the system font, tuned in ADRs 0040, 0084, 0085, 0087.
    public var reply = FontTokens.system
    /// Code in replies (inline chips, code blocks).
    public var replyMono = FontTokens.systemMono

    public static let system = "system"
    public static let systemMono = "system-mono"

    public init() {}

    public init(chrome: String, chromeMono: String, reply: String, replyMono: String) {
        self.chrome = chrome
        self.chromeMono = chromeMono
        self.reply = reply
        self.replyMono = replyMono
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = FontTokens()
        chrome = try c.decodeIfPresent(String.self, forKey: .chrome) ?? d.chrome
        chromeMono = try c.decodeIfPresent(String.self, forKey: .chromeMono) ?? d.chromeMono
        reply = try c.decodeIfPresent(String.self, forKey: .reply) ?? d.reply
        replyMono = try c.decodeIfPresent(String.self, forKey: .replyMono) ?? d.replyMono
    }
}

/// Turns a family name into fonts, for SwiftUI and AppKit alike.
public enum FontFamily {
    /// An AppKit font of `family` at `size` and `weight`. Monospaced families keep the system's monospaced
    /// face as their fallback.
    public static func nsFont(_ family: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        BundledFonts.registerOnce()
        switch family {
        case FontTokens.system: return .systemFont(ofSize: size, weight: weight)
        case FontTokens.systemMono: return .monospacedSystemFont(ofSize: size, weight: weight)
        default:
            let key = Key(family: family, size: size, weight: weight.rawValue)
            if let font = cache.withLockUnchecked({ $0.ns[key] }) { return font }
            let descriptor = NSFontDescriptor(fontAttributes: [
                .family: family,
                .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
            ])
            if let font = NSFont(descriptor: descriptor, size: size), font.familyName == family {
                cache.withLockUnchecked { $0.ns[key] = font }
                return font
            }
            // Not cached: a family installed later is found on the next call.
            return family.localizedCaseInsensitiveContains("mono")
                ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        }
    }

    /// The same as a SwiftUI font.
    public static func font(_ family: String, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch family {
        case FontTokens.system: return .system(size: size, weight: weight)
        case FontTokens.systemMono: return .system(size: size, weight: weight, design: .monospaced)
        default:
            let key = Key(family: family, size: size, weight: weight.nsWeight.rawValue)
            if let font = cache.withLockUnchecked({ $0.swiftUI[key] }) { return font }
            let ns = nsFont(family, size: size, weight: weight.nsWeight)
            let font = Font(ns)
            if ns.familyName == family { cache.withLockUnchecked { $0.swiftUI[key] = font } }
            return font
        }
    }

    /// Fonts by family, size and weight. Chrome text asks for its font in every view body, and a new `NSFont` from
    /// a descriptor each time was a visible part of a scroll's cost (and a new `Font` identity for SwiftUI to diff).
    private struct Key: Hashable { let family: String; let size: CGFloat; let weight: CGFloat }
    private struct Cache { var ns: [Key: NSFont] = [:]; var swiftUI: [Key: Font] = [:] }
    private static let cache = OSAllocatedUnfairLock(uncheckedState: Cache())  // fonts are immutable
}

extension Font.Weight {
    var nsWeight: NSFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

/// Fonts shipped in the Layouts bundle, SIL Open Font License 1.1: Geist and Geist Mono (`Fonts/Geist-OFL.txt`),
/// JetBrains Mono (`Fonts/JetBrainsMono-OFL.txt`).
/// Registered for this process only, the first time a font is asked for, or by `warmUp()` at launch.
public enum BundledFonts {
    nonisolated(unsafe) private static var registered = false
    private static let lock = NSLock()
    private static let urls = (Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: "Fonts") ?? [])
        + (Bundle.module.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])

    static func registerOnce() {
        lock.lock(); defer { lock.unlock() }
        guard !registered else { return }
        registered = true
        guard !urls.isEmpty else { return }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }

    /// Registers the fonts and draws a glyph in each, and in the system fonts, on a background thread (ADR 0166).
    /// A font's first draw works out which languages it covers, and the first string drawn sets up AppKit's text
    /// drawing: work that otherwise ran on the main thread before the window first showed.
    public static func warmUp() {
        DispatchQueue.global(qos: .userInitiated).async {
            registerOnce()
            guard let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            defer { NSGraphicsContext.current = nil }
            // By PostScript name, so the font that name lookups resolve to is the one warmed: a font made from the
            // file's own descriptor is a separate font, and warms nothing.
            let names = urls.flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor] ?? [] }
                .compactMap { CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String }
            let fonts = names.compactMap { NSFont(name: $0, size: 12) }
                + [.systemFont(ofSize: 12), .monospacedSystemFont(ofSize: 12, weight: .regular)]
            for font in fonts { NSAttributedString(string: "a", attributes: [.font: font]).draw(at: .zero) }
        }
    }
}
