import AppCore
import Layouts
import SessionIndex
import SwiftUI

/// Sidebar list of Sessions. Workspaces and Sections arrive in step 4.
struct SessionListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: Binding(get: { model.selectedSessionID }, set: { model.select($0) })) {
            ForEach(model.sessions, id: \.id) { s in
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.displayName).lineLimit(1)
                    Text(s.cwd ?? s.encodedFolder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .tag(Optional(s.sessionID))
            }
        }
        .overlay {
            if model.sessions.isEmpty {
                ContentUnavailableView(model.indexing ? "Indexing…" : "No Sessions",
                                       systemImage: "text.bubble")
            }
        }
    }
}

/// Stand-in for the transcript (step 5).
struct TranscriptPlaceholderView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.selectedSession {
            ContentUnavailableView(s.displayName, systemImage: "text.bubble",
                                   description: Text(s.cwd ?? ""))
        } else {
            ContentUnavailableView("Select a Session", systemImage: "sidebar.left")
        }
    }
}

/// Diagnostics: Layout source and errors, index status. Grows in step 21.
struct DebugPanelView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            LabeledContent("Layout", value: model.layouts.source == .bundled ? "bundled default" : "user file")
            if let error = model.layouts.lastError {
                LabeledContent("Layout error") { Text(error.description).foregroundStyle(.red) }
            }
            LabeledContent("Sessions indexed", value: "\(model.sessions.count)")
            if let error = model.lastIndexError {
                LabeledContent("Index error") { Text(error).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }
}
