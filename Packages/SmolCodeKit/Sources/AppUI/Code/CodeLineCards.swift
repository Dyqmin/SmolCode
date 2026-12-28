import AppKit
import Layouts
import SwiftUI

/// The cards under lines (code comments): hosted SwiftUI views laid over the room `CodeLineRoom` makes for them.
@MainActor
final class CodeLineCards {
    private final class Host {
        let controller: NSHostingController<AnyView>
        var line: Int
        var height: CGFloat = 0
        init(controller: NSHostingController<AnyView>, line: Int) {
            self.controller = controller
            self.line = line
        }
    }

    private let room: CodeLineRoom
    private var cards: [LineCard] = []
    private var hosts: [String: Host] = [:]
    private var width: CGFloat = 0

    init(room: CodeLineRoom) { self.room = room }

    /// The space between a line and its card, and between cards.
    private var gap: CGFloat { room.theme.spacing.xs }

    private var cardWidth: CGFloat {
        guard let textView = room.textView, let container = textView.textContainer else { return 0 }
        let width = container.widthTracksTextView ? container.size.width
            : (textView.enclosingScrollView?.contentSize.width ?? 0) - 2 * textView.textContainerInset.width
        return max(0, width - 2 * container.lineFragmentPadding)
    }

    func set(_ cards: [LineCard]) {
        guard let textView = room.textView else { return }
        self.cards = cards
        var kept = Set<String>()
        for card in cards {
            kept.insert(card.id)
            let host = hosts[card.id] ?? {
                let controller = NSHostingController(rootView: AnyView(EmptyView()))
                controller.sizingOptions = []
                controller.view.frame = NSRect(x: 0, y: 0, width: cardWidth, height: 1)
                textView.addSubview(controller.view)
                let host = Host(controller: controller, line: card.line)
                hosts[card.id] = host
                return host
            }()
            host.line = card.line
            host.controller.rootView = wrap(card)
        }
        for (id, host) in hosts where !kept.contains(id) {
            host.controller.view.removeFromSuperview()
            hosts[id] = nil
        }
        layout()
    }

    /// The text view's width, or the scroll view's, may have changed.
    func widthChanged() {
        guard cardWidth != width else { return }
        width = cardWidth
        set(cards)
    }

    private func wrap(_ card: LineCard) -> AnyView {
        let id = card.id
        return AnyView(card.view
            .environment(\.theme, room.theme)
            .frame(width: cardWidth)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                self?.heightChanged(id, height)
            })
    }

    private func heightChanged(_ id: String, _ height: CGFloat) {
        guard let host = hosts[id], abs(host.height - height) > 0.5 else { return }
        host.height = height
        layout()
    }

    /// Gives each line the room for what goes around it, and lays the cards over theirs.
    func layout() {
        guard let textView = room.textView, let storage = textView.textStorage else { return }
        var wanted: [Int: CGFloat] = [:]
        for card in cards {
            guard let host = hosts[card.id], host.height > 0, let line = room.text.shownLine(card.line - 1) else { continue }
            wanted[line, default: gap] += host.height + gap
        }
        room.setCards(wanted)
        let origin = textView.textContainerOrigin
        let padding = textView.textContainer?.lineFragmentPadding ?? 0
        var next: [Int: CGFloat] = [:]
        for card in cards {
            guard let host = hosts[card.id] else { continue }
            guard let line = room.text.shownLine(card.line - 1),
                  let range = room.range(of: line), range.length > 0 || storage.length == 0,
                  let y = next[line] ?? room.lineRect(line).map({ $0.maxY + gap }) else {
                host.controller.view.isHidden = true
                continue
            }
            host.controller.view.isHidden = host.height == 0
            host.controller.view.frame = NSRect(x: origin.x + padding, y: y, width: cardWidth, height: max(host.height, 1))
            next[line] = y + host.height + gap
        }
        room.gutter?.needsDisplay = true
    }
}
