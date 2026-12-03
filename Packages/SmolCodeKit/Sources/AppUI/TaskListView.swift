import Layouts
import ReadModel
import SwiftUI

/// The Task list (ADR 0104): the transcript's newest one as a quiet card with every item; earlier ones as a
/// one-line summary that opens to the list as it was then.
struct TaskListView: View {
    let list: TaskList
    let isLatest: Bool
    let expanded: Bool
    let toggle: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        if isLatest {
            items
                .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .wash(radius: theme.radius.bubble, opacity: 0.04)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Task list, \(progress)")
        } else {
            Disclosure(title: summary, systemImage: "checklist", expanded: expanded, toggle: toggle) {
                items
                    .padding(theme.spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .wash(radius: theme.radius.medium, opacity: 0.04)
            }
        }
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            if list.items.isEmpty {
                Text("The task list is empty.").font(.ui(size: theme.type.secondary)).foregroundStyle(.secondary)
            }
            ForEach(list.items.indices, id: \.self) { i in
                TaskListItemView(item: list.items[i])
            }
        }
    }

    private var progress: String { "\(list.completed) of \(list.items.count) done" }

    /// "Task list · 2 of 5 done · Run the generator", or "… · all done".
    private var summary: String {
        if list.isDone { return "Task list · all \(list.items.count) done" }
        var parts = ["Task list", progress]
        if let current = list.current { parts.append(current.text) }
        return parts.joined(separator: " · ")
    }
}

struct TaskListItemView: View {
    let item: TaskListItem
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.spacing.s) {
            icon.font(.ui(size: theme.type.secondary)).frame(width: theme.controls.icon - theme.spacing.xs)
            Text(item.text)
                .font(.ui(size: theme.type.secondary, weight: item.status == .inProgress ? .medium : .regular))
                .foregroundStyle(item.status == .inProgress ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.text), \(statusText)")
    }

    @ViewBuilder private var icon: some View {
        switch item.status {
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .inProgress: Image(systemName: "circle.circle").foregroundStyle(.tint)
        case .pending: Image(systemName: "circle.dashed").foregroundStyle(.tertiary)
        }
    }

    private var statusText: String {
        switch item.status {
        case .completed: "done"
        case .inProgress: "in progress"
        case .pending: "not started"
        }
    }
}
