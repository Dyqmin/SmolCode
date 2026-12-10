import AppKit
import Foundation
import ReadModel
import Synchronization

/// What the app knows about pull requests, by URL (ADR 0153). Today the transcript's `pr-link` lines add the
/// Sessions' PRs, without a title. The PR App tools (the desktop app's `ccd_pr`: `get_status`, `bind_pr`) are
/// meant to fill in `title` and `state` through `update`; a reply's PR links then read "repo#N · title"
/// without other changes, since `version` is part of the reply text's cache key (`ReplyTextStyle`).
final class PullRequestDirectory: Sendable {
    struct Info: Sendable, Equatable {
        var ref: PullRequestRef
        var title: String?
        /// The forge's state ("open", "draft", "merged", "closed"), when known.
        var state: String?
    }

    static let shared = PullRequestDirectory()

    private struct State {
        var infos: [String: Info] = [:]
        var version = 0
    }
    private let state = Mutex(State())

    /// Bumped whenever something a reply shows changes (a title or state), never for a ref alone.
    var version: Int { state.withLock { $0.version } }

    func info(for url: String) -> Info? {
        guard let ref = PullRequests.ref(url) else { return nil }
        return state.withLock { $0.infos[ref.url] }
    }

    /// PRs the transcript names (`pr-link`). Adds what's new; never changes what's shown.
    func note(_ refs: [PullRequestRef]) {
        state.withLock { s in
            for ref in refs where s.infos[ref.url] == nil { s.infos[ref.url] = Info(ref: ref) }
        }
    }

    /// A forge's answer for a PR (for the PR App tools, ADR 0153).
    func update(_ ref: PullRequestRef, title: String?, state newState: String?) {
        state.withLock { s in
            let info = Info(ref: ref, title: title, state: newState)
            guard s.infos[ref.url] != info else { return }
            s.infos[ref.url] = info
            s.version += 1
        }
    }

    /// The PR glyph drawn before a pull request link, like the desktop app's: the link's size, in purple.
    static func glyph(for font: NSFont) -> NSAttributedString {
        let config = NSImage.SymbolConfiguration(pointSize: font.pointSize * 0.85, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemPurple]))
        guard let image = NSImage(systemSymbolName: "arrow.triangle.pull", accessibilityDescription: "Pull request")?
            .withSymbolConfiguration(config) else { return NSAttributedString() }
        let attachment = NSTextAttachment()
        attachment.image = image
        let size = image.size
        // Centered on the text's x-height, like an inline icon.
        attachment.bounds = NSRect(x: 0, y: (font.capHeight - size.height) / 2, width: size.width, height: size.height)
        let out = NSMutableAttributedString(attachment: attachment)
        out.append(NSAttributedString(string: "\u{2009}", attributes: [.font: font]))
        return out
    }

    /// A PR link's text: the link as written, or "repo#N" for a bare URL; then " · title" once a title is known.
    static func linkText(_ text: String, ref: PullRequestRef, info: Info?) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let isReference = trimmed == ref.reference || trimmed == "#\(ref.number)" || PullRequests.ref(trimmed) != nil
        let base = PullRequests.ref(trimmed) != nil ? ref.reference : text
        guard isReference, let title = info?.title, !title.isEmpty else { return base }
        return base + " · " + title
    }
}
