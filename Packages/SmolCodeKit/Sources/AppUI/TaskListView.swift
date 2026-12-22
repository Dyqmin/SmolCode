import Layouts
import ReadModel
import SwiftUI

/// The Task list of the running turn (ADR 0104, 0105): a quiet card with every item. Only shown while the turn
/// runs; the transcript leaves earlier lists out, like the desktop app.
struct TaskListView: View {
    let list: TaskList
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.s) {
            ForEach(list.items.indices, id: \.self) { i in
                TaskListItemView(item: list.items[i])
            }
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wash(radius: theme.radius.bubble, opacity: 0.04)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task list, \(list.completed) of \(list.items.count) done")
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
                .foregroundStyle(item.status == .inProgress ? .textPrimary : .textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.text), \(statusText)")
    }

    @ViewBuilder private var icon: some View {
        switch item.status {
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.textSecondary)
        case .inProgress: Image(systemName: "circle.circle").foregroundStyle(.tint)
        case .pending: Image(systemName: "circle.dashed").foregroundStyle(.textTertiary)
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

