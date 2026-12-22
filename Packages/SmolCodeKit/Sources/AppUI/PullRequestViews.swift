import AppKit
import Git
import Layouts
import SwiftUI

/// How pull requests read at a glance (ADR 0177): GitHub's colours, open green, draft gray, merged a soft
/// purple, closed red; gray until GitHub has answered.
enum PullRequestLook: Equatable, CaseIterable {
    case open, draft, merged, closed, unknown

    init(_ status: PullRequestStatus?) {
        switch status?.state {
        case .open?: self = status!.isDraft ? .draft : .open
        case .merged?: self = .merged
        case .closed?: self = .closed
        case nil: self = .unknown
        }
    }

    /// A Session's PRs as one: the most active state wins (an open PR over a merged one).
    static func summary(_ items: [PullRequestsModel.Item]) -> PullRequestLook {
        let looks = Set(items.map { PullRequestLook($0.status) })
        return [.open, .draft, .merged, .closed].first { looks.contains($0) } ?? .unknown
    }

    var symbol: String { self == .merged ? "arrow.triangle.merge" : "arrow.triangle.pull" }

    var label: String {
        switch self {
        case .open: "Open"
        case .draft: "Draft"
        case .merged: "Merged"
        case .closed: "Closed"
        case .unknown: "Pull request"
        }
    }

    /// `onSelection`: on the selected sidebar row (ADR 0184).
    func color(_ theme: Theme, onSelection: Bool = false) -> Color {
        if onSelection {
            switch self {
            case .open: return theme.colorOnSelection(\.added)
            case .closed: return theme.colorOnSelection(\.removed)
            case .draft, .unknown: return theme.palette.color(\.onSelection).opacity(Palette.mutedOnSelection)
            case .merged where theme.surface == .ink: return theme.colorOnSelection(\.merged)
            case .merged: break
            }
        }
        return switch self {
        case .open: theme.palette.color(\.added)
        case .draft: theme.textColor(.secondary)
        // The macOS theme has one palette for both appearances: the system purple adapts.
        case .merged: theme.surface == .ink ? theme.palette.color(\.merged) : Color(nsColor: .systemPurple)
        case .closed: theme.palette.color(\.removed)
        case .unknown: theme.textColor(.tertiary)
        }
    }
}

/// The sidebar row's PR mark (ADR 0177): the glyph in the state's colour, the count when there's more than one, and on
/// hover a card listing them beside the sidebar, like the desktop app (ADR 0179).
struct PullRequestBadge: View {
    let items: [PullRequestsModel.Item]
    var onSelection = false
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @State private var overBadge = false
    @State private var overCard = false
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        let look = PullRequestLook.summary(items)
        HStack(spacing: theme.spacing.xxs) {
            Image(systemName: look.symbol)
            if items.count > 1 { Text(verbatim: "\(items.count)").monospacedDigit() }
        }
        .font(.ui(size: theme.type.uiCaption, weight: .semibold))
        .foregroundStyle(look.color(theme, onSelection: onSelection))
        .contentShape(Rectangle())
        .onHover { overBadge = $0; follow() }
        .hoverCard(isPresented: shown, rows: items.count) {
            // The card is a window of its own: it gets the theme and appearance here.
            PullRequestList(items: items, problem: problem, onOpen: close)
                .onHover { overCard = $0; follow() }
                .environment(\.theme, theme).environment(\.colorScheme, colorScheme).themedText(theme)
        }
    }

    /// Why titles or states are missing, when GitHub couldn't be asked for one of these PRs.
    private var problem: GitHubProblem? {
        guard items.contains(where: { $0.status == nil }) else { return nil }
        return items.lazy.compactMap { model.pullRequests.problems[$0.host] }.first
    }

    /// Opens a moment after the pointer arrives, and stays while it's over the badge or the card.
    private func follow() {
        pending?.cancel()
        let want = overBadge || overCard
        guard want != shown else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(want ? 350 : 200))
            guard !Task.isCancelled else { return }
            shown = overBadge || overCard
        }
    }

    /// After a click opens a PR in the browser: the card goes, and doesn't come back with the app.
    private func close() {
        pending?.cancel()
        overBadge = false
        overCard = false
        shown = false
    }
}

/// A Session's pull requests on a raised card: per PR the title, then state · repository and number, and the lines
/// added and removed. A click opens one on the forge.
struct PullRequestList: View {
    let items: [PullRequestsModel.Item]
    let problem: GitHubProblem?
    var onOpen: () -> Void = {}
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { PullRequestListRow(item: $0, onOpen: onOpen) }
            if let note {
                Text(note)
                    .font(.ui(size: theme.type.uiSmall)).foregroundStyle(theme.textColor(.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
            }
        }
        .padding(theme.spacing.s)
        .frame(width: 352)  // raw: the desktop app's PR card
        .raisedPanel(theme, shadow: false)
    }

    private var note: String? {
        switch problem {
        case .ghMissing?: "Install the GitHub CLI (gh) and sign in to see titles and states."
        case .notSignedIn(let host)?: "Sign in with gh auth login --hostname \(host) to see titles and states."
        case .rateLimited?: "GitHub's rate limit is reached; titles and states come later."
        case .failed(let why)?: "Couldn't ask GitHub: \(why)"
        case nil: nil
        }
    }
}

struct PullRequestListRow: View {
    let item: PullRequestsModel.Item
    var onOpen: () -> Void = {}
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let look = PullRequestLook(item.status)
        Button {
            if let url = URL(string: item.url) { NSWorkspace.shared.open(url) }
            onOpen()
        } label: {
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(item.status.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? item.reference)
                    .font(.ui(size: theme.type.ui))
                    .foregroundStyle(theme.textColor(.primary))
                    .lineLimit(1).truncationMode(.tail)
                HStack(spacing: theme.spacing.xs) {
                    HStack(spacing: theme.spacing.xxs) {
                        Image(systemName: look.symbol)
                        Text(look.label)
                    }
                    .foregroundStyle(look.color(theme))
                    // Verbatim: a PR number is a name, not a quantity ("#26428", never "#26,428").
                    Text(verbatim: "· \(item.repository) #\(item.number)")
                        .foregroundStyle(theme.textColor(.secondary)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: theme.spacing.s)
                    if let added = item.status?.additions, let removed = item.status?.deletions {
                        Text(verbatim: "+\(added)").foregroundStyle(theme.palette.color(\.added))
                        Text(verbatim: "−\(removed)").foregroundStyle(theme.palette.color(\.removed))
                    }
                }
                .font(.ui(size: theme.type.uiSmall)).monospacedDigit()
            }
            .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.s - theme.spacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
                .fill(theme.textColor(.primary).opacity(hovering ? Wash.hover : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.url)
        .accessibilityLabel("\(item.status?.title ?? item.reference), \(look.label), \(item.reference)")
    }
}

extension PullRequestsModel.Item {
    /// "acme/webapp#42".
    var reference: String { "\(repository)#\(number)" }
}
