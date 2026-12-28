import AppKit
import Layouts

/// The bars standing for folded lines (ADR 0145): drawn in the room between the lines and in the gutter, hovered and clicked.
@MainActor
final class CodeFoldBars {
    private let room: CodeLineRoom
    private let place: CodeScrollPlace
    weak var ruler: LineNumberRuler?
    private var hovered: FoldHit?
    /// Shows these lines of the file.
    var onExpand: ((Range<Int>) -> Void)?

    init(room: CodeLineRoom, place: CodeScrollPlace) {
        self.room = room
        self.place = place
    }

    /// The fold bar at `point` (text view coordinates) and what a click there shows: in the gutter (`gutter`, the
    /// ruler's x) the arrow there, elsewhere all its lines.
    func hit(at point: NSPoint, gutter: CGFloat?) -> FoldHit? {
        guard let folded = room.text.folded, let ruler, let textView = room.textView,
              let lines = room.lines(in: NSRect(x: 0, y: point.y - 1, width: textView.bounds.width, height: 2)),
              let (fold, frame) = room.foldRects(lines).first(where: { $0.1.minY <= point.y && point.y < $0.1.maxY })
        else { return nil }
        guard let gutter else { return FoldHit(fold: fold, arrow: .all, gutter: false) }
        let arrows = ruler.arrowRects(LineFolds.arrows(fold, lineCount: folded.lineCount), height: frame.height)
        let arrow = arrows.min { abs($0.1.midX - gutter) < abs($1.1.midX - gutter) }?.0 ?? .all
        return FoldHit(fold: fold, arrow: arrow, gutter: true)
    }

    /// The pointer moved over a fold's bar (or off them): its wash deepens, and it says what a click does.
    func hover(_ hit: FoldHit?) {
        guard hit != hovered, let textView = room.textView else { return }
        hovered = hit
        textView.toolTip = hit.map { $0.gutter ? nil : $0.arrow.help($0.fold) } ?? nil
        ruler?.foldHelp = hit.flatMap { $0.gutter ? $0.arrow.help($0.fold) : nil }
        room.redraw()
    }

    /// A click on a fold's bar in the text shows all its lines.
    func click(at point: NSPoint) -> Bool {
        guard let hit = hit(at: point, gutter: nil) else { return false }
        expand(hit)
        return true
    }

    /// Shows a fold's lines, keeping the lines above its bar where they are.
    func expand(_ hit: FoldHit) {
        guard let onExpand, place.keepAbove(fold: hit.fold) else { return }
        hovered = nil
        onExpand(hit.arrow.lines(of: hit.fold))
    }

    /// Draws the fold bars meeting `rect`: a wash, deeper under the pointer, and how many lines are folded.
    func draw(_ lines: ClosedRange<Int>, in rect: NSRect) {
        guard let textView = room.textView else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.ui(size: room.theme.type.uiCaption), .foregroundColor: ThemeText.color(.secondary, in: room.theme),
        ]
        let x = textView.textContainerOrigin.x + (textView.textContainer?.lineFragmentPadding ?? 0)
        for (fold, frame) in room.foldRects(lines) where frame.intersects(rect) {
            wash(hovered: hovered?.fold == fold).setFill()
            frame.intersection(rect).fill(using: .sourceOver)
            let label = "\(fold.count) unchanged line\(fold.count == 1 ? "" : "s")" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: x, y: frame.midY - size.height / 2), withAttributes: attributes)
        }
    }

    /// The same wash across the gutter (`fill`, for a rect of the text view), and the arrows.
    func drawGutter(_ lines: ClosedRange<Int>, fill: (NSRect, NSColor) -> Void) {
        guard let folded = room.text.folded, let textView = room.textView, let ruler else { return }
        for (fold, frame) in room.foldRects(lines) {
            fill(frame, wash(hovered: hovered?.fold == fold))
            let y = ruler.convert(NSPoint(x: 0, y: frame.minY), from: textView).y
            let arrows = LineFolds.arrows(fold, lineCount: folded.lineCount)
            for (arrow, rect) in ruler.arrowRects(arrows, height: frame.height) {
                let hovered = hovered.map { $0.fold == fold && $0.gutter && $0.arrow == arrow } ?? false
                ruler.drawArrow(arrow, in: rect.offsetBy(dx: 0, dy: y), hovered: hovered)
            }
        }
    }

    private func wash(hovered: Bool) -> NSColor {
        CodeTextView.textColor(room.theme).withAlphaComponent(hovered ? 0.1 : 0.05)  // raw: the fold bar's wash
    }
}
