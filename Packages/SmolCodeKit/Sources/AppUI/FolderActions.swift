import AppKit
import SwiftUI

/// The code editors a folder can be opened in, by bundle ID; the menu lists the installed ones in this order.
struct CodeEditor: Identifiable, Equatable {
    let id: String
    let name: String

    static let all: [CodeEditor] = [
        CodeEditor(id: "com.microsoft.VSCode", name: "Visual Studio Code"),
        CodeEditor(id: "com.microsoft.VSCodeInsiders", name: "VS Code Insiders"),
        CodeEditor(id: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        CodeEditor(id: "com.exafunction.windsurf", name: "Windsurf"),
        CodeEditor(id: "dev.zed.Zed", name: "Zed"),
        CodeEditor(id: "com.apple.dt.Xcode", name: "Xcode"),
        CodeEditor(id: "com.jetbrains.WebStorm", name: "WebStorm"),
        CodeEditor(id: "com.jetbrains.intellij", name: "IntelliJ IDEA"),
        CodeEditor(id: "com.jetbrains.intellij.ce", name: "IntelliJ IDEA CE"),
        CodeEditor(id: "com.jetbrains.pycharm", name: "PyCharm"),
        CodeEditor(id: "com.jetbrains.goland", name: "GoLand"),
        CodeEditor(id: "com.jetbrains.rustrover", name: "RustRover"),
        CodeEditor(id: "com.google.android.studio", name: "Android Studio"),
        CodeEditor(id: "com.sublimetext.4", name: "Sublime Text"),
        CodeEditor(id: "com.panic.Nova", name: "Nova"),
    ]

    /// Looked up once a run: menus are built with every row.
    @MainActor static let installed = all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil }
}

/// Show in Finder, Open in Editor and Copy Path for a Session's folder or a worktree's (ADR 0204).
struct FolderActions: View {
    let folder: URL?

    var body: some View {
        Group {
            Button("Show in Finder", systemImage: "folder") {
                if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            if CodeEditor.installed.count == 1, let editor = CodeEditor.installed.first {
                Button("Open in \(editor.name)", systemImage: "chevron.left.forwardslash.chevron.right") { open(in: editor) }
            } else if !CodeEditor.installed.isEmpty {
                Menu("Open in Editor", systemImage: "chevron.left.forwardslash.chevron.right") {
                    ForEach(CodeEditor.installed) { editor in Button(editor.name) { open(in: editor) } }
                }
            }
            Button("Copy Path", systemImage: "doc.on.doc") {
                guard let folder else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.path, forType: .string)
            }
        }
        .disabled(folder == nil)
    }

    private func open(in editor: CodeEditor) {
        guard let folder, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: editor.id) else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
