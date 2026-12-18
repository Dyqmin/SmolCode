import AppKit
import Git
import Layouts
import SwiftUI

/// How pull requests read at a glance (ADR 0177): GitHub's colours, open green, draft gray, merged purple (like the
/// transcript's PR glyph, ADR 0153), closed red; gray until GitHub has answered.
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

    func color(_ theme: Theme) -> Color {
        switch self {
        case .open: theme.palette.color(\.added)
        case .draft: theme.textColor(.secondary)
        case .merged: Color(nsColor: .systemPurple)
        case .closed: theme.palette.color(\.removed)
        case .unknown: theme.textColor(.tertiary)
        }
    }
}

/// The sidebar row's PR mark (ADR 0177): the glyph in the state's colour, the count when there's more than one, and on
/// hover a popover listing them, like the desktop app.
struct PullRequestBadge: View {
    let items: [PullRequestsModel.Item]
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var overBadge = false
    @State private var overList = false
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    var body: some View {
        let look = PullRequestLook.summary(items)
        HStack(spacing: theme.spacing.xxs) {
            Image(systemName: look.symbol)
            if items.count > 1 { Text("\(items.count)").monospacedDigit() }
        }
        .font(.ui(size: theme.type.uiCaption, weight: .semibold))
        .foregroundStyle(look.color(theme))
        .contentShape(Rectangle())
        .onHover { overBadge = $0; follow() }
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            PullRequestList(items: items)
                .onHover { overList = $0; follow() }
                .environment(model).themedPresentation(theme)
        }
    }

    /// Opens a moment after the pointer arrives, and stays while it's over the badge or the list.
    private func follow() {
        pending?.cancel()
        let want = overBadge || overList
        guard want != shown else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(want ? 350 : 200))
            guard !Task.isCancelled else { return }
            shown = overBadge || overList
        }
    }
}

/// A Session's pull requests: title, state, repository and number, lines added and removed. A click opens one on the
/// forge.
struct PullRequestList: View {
    let items: [PullRequestsModel.Item]
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.xxs) {
            ForEach(items) { PullRequestListRow(item: $0) }
            if let note = note {
                Text(note)
                    .font(.ui(.caption)).foregroundStyle(theme.textColor(.tertiary))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
            }
        }
        .padding(theme.spacing.xs)
        .frame(width: 320)  // raw: about the desktop app's PR list
    }

    /// Why titles or states are missing, when GitHub couldn't be asked for one of these PRs.
    private var note: String? {
        guard items.contains(where: { $0.status == nil }) else { return nil }
        let problem = items.lazy.compactMap { model.pullRequests.problems[$0.host] }.first
        switch problem {
        case .ghMissing?: return "Install the GitHub CLI (gh) and sign in to see titles and states."
        case .notSignedIn(let host)?: return "Sign in with gh auth login --hostname \(host) to see titles and states."
        case .rateLimited?: return "GitHub's rate limit is reached; titles and states come later."
        case .failed(let why)?: return "Couldn't ask GitHub: \(why)"
        case nil: return nil
        }
    }
}

struct PullRequestListRow: View {
    let item: PullRequestsModel.Item
    @Environment(\.theme) private var theme
    @State private var hovering = false

    var body: some View {
        let look = PullRequestLook(item.status)
        Button {
            if let url = URL(string: item.url) { NSWorkspace.shared.open(url) }
        } label: {
            VStack(alignment: .leading, spacing: theme.spacing.xxs) {
                Text(item.status.map(\.title).flatMap { $0.isEmpty ? nil : $0 } ?? item.reference)
                    .font(.ui(.callout).weight(.medium))
                    .foregroundStyle(theme.textColor(.primary))
                    .lineLimit(1).truncationMode(.tail)
                HStack(spacing: theme.spacing.xs) {
                    HStack(spacing: theme.spacing.xxs) {
                        Image(systemName: look.symbol)
                        Text(look.label)
                    }
                    .foregroundStyle(look.color(theme))
                    Text("·").foregroundStyle(theme.textColor(.tertiary))
                    Text("\(item.repository) #\(item.number)").foregroundStyle(theme.textColor(.secondary)).lineLimit(1)
                    Spacer(minLength: theme.spacing.s)
                    if let added = item.status?.additions, let removed = item.status?.deletions {
                        Text("+\(added)").foregroundStyle(theme.palette.color(\.added))
                        Text("−\(removed)").foregroundStyle(theme.palette.color(\.removed))
                    }
                }
                .font(.ui(.caption)).monospacedDigit()
            }
            .padding(.horizontal, theme.spacing.s).padding(.vertical, theme.spacing.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
                .fill(theme.textColor(.primary).opacity(hovering ? 0.07 : 0)))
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
