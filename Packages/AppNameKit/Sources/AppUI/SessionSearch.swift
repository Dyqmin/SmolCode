import AppCore
import AppKit
import Layouts
import ReadModel
import SessionIndex
import SwiftUI

/// Which Sessions Session search lists (ADR 0046).
enum SessionSearchScope: String, CaseIterable, Identifiable {
    /// The current Workspace's Sections.
    case workspace
    /// Sessions in no Section: the import list.
    case unsorted
    /// Every Session; opening one in another Workspace switches to it.
    case all

    var id: String { rawValue }
    var title: String {
        switch self {
        case .workspace: "This Workspace"
        case .unsorted: "Unsorted"
        case .all: "All"
        }
    }
}

/// One row of Session search: the Session, and the prompt that matched the query, if the match came from
/// prompt text.
struct SessionSearchResult: Identifiable, Equatable {
    var session: SearchableSession
    var matchedPrompt: String?
    var id: String { session.id }
}

/// Ranking, kept pure for tests. Fuzzy matching runs over the short fields only (name, folder, branch,
/// Section): over long prose a subsequence matches almost anything. Prompt text is matched by full-text search
/// (every word as a prefix) and those Sessions follow the fuzzy matches.
enum SessionSearchRanking {
    static func rank(_ sessions: [SearchableSession], query: String, label: (SearchableSession) -> String,
                     promptHits: [PromptHit]) -> [SessionSearchResult] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sessions.map { SessionSearchResult(session: $0) } }  // most recent first
        let words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        var scored: [(SessionSearchResult, Int, Int)] = []
        var seen = Set<String>()
        for (index, s) in sessions.enumerated() {
            let name = s.summary.title ?? s.summary.firstPrompt ?? ""
            let folder = s.summary.cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let others = [folder, s.summary.gitBranch ?? "", label(s)].joined(separator: " ")
            // Every word has to match, in the name or (scored lower, so names win) in the other fields.
            var score = 0
            var matched = true
            for word in words {
                let best = max(FuzzyMatcher.score(word, in: name) ?? -1, (FuzzyMatcher.score(word, in: others).map { $0 - 15 }) ?? -1)
                guard best >= 0 else { matched = false; break }
                score += best
            }
            guard matched else { continue }
            scored.append((SessionSearchResult(session: s), score, index))
            seen.insert(s.id)
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }
        var results = scored.map(\.0)
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for hit in promptHits where !seen.contains(hit.sessionId) {
            guard let s = byID[hit.sessionId] else { continue }
            results.append(SessionSearchResult(session: s, matchedPrompt: hit.text))
            seen.insert(hit.sessionId)
        }
        return results
    }
}

/// State of one Session search presentation.
@MainActor @Observable
final class SessionSearchModel {
    var scope: SessionSearchScope { didSet { refresh() } }
    var query = "" { didSet { refresh() } }
    private(set) var results: [SessionSearchResult] = []
    var highlighted: String?

    @ObservationIgnored let app: AppModel
    @ObservationIgnored private(set) var sessions: [SearchableSession] = []
    @ObservationIgnored private(set) var sections: [Int64: SectionRecord] = [:]
    @ObservationIgnored private var workspaceNames: [Int64: String] = [:]
    /// Fork → its original, across all Sessions (ADR 0039), to mark forks in the list and preview.
    @ObservationIgnored private(set) var originalOf: [String: SessionSummary] = [:]

    init(app: AppModel, scope: SessionSearchScope) {
        self.app = app
        self.scope = scope
        sessions = (try? app.store.db.read { try SessionIndexStore.searchableSessions($0) }) ?? []
        let all = (try? app.store.db.read { try SessionIndexStore.allSections($0) }) ?? []
        sections = Dictionary(all.compactMap { s in s.id.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        workspaceNames = Dictionary(app.sidebar.workspaces.compactMap { w in w.id.map { ($0, w.name) } }, uniquingKeysWith: { a, _ in a })
        for family in ForkFamilies.group(sessions.map(\.summary)) {
            for fork in family.forks { originalOf[fork.id] = family.session }
        }
        refresh()
    }

    var unsortedCount: Int { sessions.count { $0.workspaceId == nil } }

    private var inScope: [SearchableSession] {
        switch scope {
        case .workspace: sessions.filter { $0.workspaceId != nil && $0.workspaceId == app.currentWorkspaceID }
        case .unsorted: sessions.filter { $0.workspaceId == nil }
        case .all: sessions
        }
    }

    private func refresh() {
        let pool = inScope
        let ids = Set(pool.map(\.id))
        let hits = query.trimmingCharacters(in: .whitespaces).count >= 2
            ? ((try? app.store.searchPrompts(query, limit: 300)) ?? []).filter { ids.contains($0.sessionId) } : []
        results = SessionSearchRanking.rank(pool, query: query, label: location, promptHits: hits)
        if highlighted == nil || !results.contains(where: { $0.id == highlighted }) { highlighted = results.first?.id }
    }

    var highlightedResult: SessionSearchResult? { results.first { $0.id == highlighted } }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == highlighted } ?? 0
        highlighted = results[max(0, min(results.count - 1, i + delta))].id
    }

    /// "Client Acme › storefront", or "Unsorted".
    func location(_ s: SearchableSession) -> String {
        guard let ws = s.workspaceId else { return "Unsorted" }
        let section = s.sectionId.flatMap { sections[$0]?.name }
        return [workspaceNames[ws], section].compactMap { $0 }.joined(separator: " › ")
    }

    /// The current Workspace's Sections, for "Add to".
    var targetSections: [SectionRecord] {
        sections.values.filter { $0.workspaceId == app.activeWorkspaceID }.sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Where importing a Session files it by default: the same rule as a new Session's first prompt
    /// (ADR 0047). Its folder's Section; a new Section for the folder when this Workspace has none; "No
    /// folder" for scratch folders (ours, or the desktop app's No-folder Sessions).
    enum ImportTarget: Equatable {
        case section(SectionRecord)
        case newFolderSection(String)
        case noFolder
    }

    func importTarget(for s: SearchableSession) -> ImportTarget {
        guard let cwd = s.summary.cwd.map(PathNormalizer.normalize), !app.isScratchFolder(cwd) else {
            if let existing = targetSections.first(where: { $0.kind == .custom && $0.name == AppModel.noFolderSectionName }) {
                return .section(existing)
            }
            return .noFolder
        }
        if let section = targetSections.first(where: { sec in
            guard let repo = sec.repoPath else { return false }
            return cwd == repo || cwd.hasPrefix(repo + "/")
        }) { return .section(section) }
        return .newFolderSection(cwd)
    }

    func importLabel(_ target: ImportTarget) -> String {
        switch target {
        case .section(let section): "Open in “\(section.name)”"
        case .newFolderSection(let path): "Open in New Section “\(URL(fileURLWithPath: path).lastPathComponent)”"
        case .noFolder: "Open in “\(AppModel.noFolderSectionName)”"
        }
    }

    /// Imports into the default target (opening an Unsorted Session, the button's main action).
    func importDefault(_ s: SearchableSession) {
        switch importTarget(for: s) {
        case .section(let section): add(s, to: section)
        case .newFolderSection: addFolder(of: s)
        case .noFolder:
            guard let ws = app.activeWorkspaceID,
                  let section = try? app.store.customSection(named: AppModel.noFolderSectionName, in: ws) else { return }
            add(s, to: section)
        }
    }

    /// Opens the Session; one in another Workspace switches the sidebar to that Workspace first. An Unsorted
    /// one is imported into this Workspace first, so it's in the sidebar like every open Session (ADR 0050).
    func open(_ s: SearchableSession) {
        if s.workspaceId == nil, app.activeWorkspaceID != nil { importDefault(s); return }
        if let ws = s.workspaceId, ws != app.currentWorkspaceID { app.switchWorkspace(ws) }
        app.select(s.summary.sessionID)
        app.sessionSearch = nil
    }

    /// Import: a manual move into one of this Workspace's Sections, then open it.
    func add(_ s: SearchableSession, to section: SectionRecord) {
        guard let id = section.id else { return }
        app.moveSession(s.summary.sessionID, toSection: id)
        open(SearchableSession(summary: s.summary, workspaceId: section.workspaceId, sectionId: id))
    }

    /// Import into a new Section for the Session's folder: the folder becomes a repo of this Workspace (ADR
    /// 0049: its other Sessions stay Unsorted).
    func addFolder(of s: SearchableSession) {
        guard let cwd = s.summary.cwd.map(PathNormalizer.normalize), let ws = app.activeWorkspaceID else { return }
        try? app.store.addRepo(cwd, to: ws)
        if let section = (try? app.store.sections(of: ws))?.first(where: { $0.repoPath == cwd }) {
            add(s, to: section)
        } else {
            open(s)
        }
    }
}

/// The Session search dialog: a fuzzy list and a live preview of the highlighted Session's transcript.
struct SessionSearchView: View {
    @State var search: SessionSearchModel
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                list.frame(width: 360)
                Divider()
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 980, height: 620)
        .onAppear { fieldFocused = true }
    }

    private var header: some View {
        VStack(spacing: theme.spacing.m) {
            HStack(spacing: theme.spacing.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a Session by name, folder, branch or anything you asked", text: $search.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: theme.type.prose))
                    .focused($fieldFocused)
                    .onKeyPress(.downArrow) { search.move(1); return .handled }
                    .onKeyPress(.upArrow) { search.move(-1); return .handled }
                    .onKeyPress(.escape) { model.sessionSearch = nil; return .handled }
                    .onKeyPress(.return, phases: .down) { press in
                        guard let r = search.highlightedResult else { return .ignored }
                        search.open(r.session)
                        return .handled
                    }
            }
            Picker("Scope", selection: $search.scope) {
                ForEach(SessionSearchScope.allCases) { scope in
                    Text(scope == .unsorted ? "Unsorted (\(search.unsortedCount))" : scope.title).tag(scope)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        .padding(theme.spacing.ml)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    ForEach(search.results) { r in
                        ResultRow(result: r, location: search.scope == .all ? search.location(r.session) : nil,
                                  forkOf: search.originalOf[r.id], highlighted: r.id == search.highlighted)
                            .id(r.id)
                            .onTapGesture(count: 2) { search.open(r.session) }
                            .simultaneousGesture(TapGesture().onEnded { search.highlighted = r.id })
                    }
                }
                .padding(theme.spacing.s)
            }
            .overlay {
                if search.results.isEmpty {
                    ContentUnavailableView(search.query.isEmpty ? "No Sessions here" : "No matches", systemImage: "magnifyingglass")
                }
            }
            .onChange(of: search.highlighted) { _, id in if let id { proxy.scrollTo(id) } }
        }
    }

    @ViewBuilder private var preview: some View {
        if let r = search.highlightedResult {
            SessionPreview(result: r, search: search).id(r.id)
        } else {
            Color.clear
        }
    }
}

private struct ResultRow: View {
    @Environment(\.theme) private var theme
    let result: SessionSearchResult
    let location: String?
    /// The original, when this Session is a fork.
    let forkOf: SessionSummary?
    let highlighted: Bool

    var body: some View {
        let s = result.session.summary
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.s) {
                if forkOf != nil {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: theme.type.uiCaption)).foregroundStyle(.secondary)
                        .accessibilityLabel("Fork")
                }
                Text(s.displayName).font(.system(size: theme.type.ui, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
                if let t = s.lastActivityAt {
                    Text(RelativeTime.short(t)).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                }
            }
            Text(result.matchedPrompt.map { "“\($0.prefix(140))”" } ?? meta(s, forkOf: forkOf))
                .font(.system(size: theme.type.uiSmall)).foregroundStyle(.secondary).lineLimit(1)
            if let location { Text(location).font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
        }
        .padding(.horizontal, theme.spacing.m).padding(.vertical, theme.spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.radius.control, style: .continuous)
            .fill(highlighted ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func meta(_ s: SessionSummary, forkOf: SessionSummary?) -> String {
        let fork = forkOf.map { $0.displayName == s.displayName ? "fork" : "fork of “\($0.displayName)”" }
        return [fork, s.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }, s.gitBranch].compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// The highlighted Session: where it lives, what to do with it, and the end of its transcript, read from the
/// JSONL like the transcript itself (zero processes).
private struct SessionPreview: View {
    let result: SessionSearchResult
    let search: SessionSearchModel
    @State private var transcript: TranscriptModel?
    @Environment(\.theme) private var theme

    /// How many rows from the end the preview shows.
    static let rowLimit = 40

    var body: some View {
        let s = result.session
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: theme.spacing.s) {
                Text(s.summary.displayName).font(.system(size: theme.type.title, weight: .semibold)).lineLimit(2)
                Text(details(s)).font(.system(size: theme.type.uiSmall)).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: theme.spacing.s) {
                    if s.workspaceId == nil, search.app.activeWorkspaceID != nil {
                        addMenu(s)
                    } else {
                        Button("Open") { search.open(s) }.buttonStyle(.washProminent)
                            .help("Open this Session (↩)")
                    }
                }
                .padding(.top, theme.spacing.xs)
            }
            .padding(theme.spacing.ml)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let transcript {
                        ForEach(transcript.rows.suffix(Self.rowLimit)) { row in
                            TranscriptRowView(row: row, content: transcript.content(for: row), expanded: false, openSteps: [],
                                              toggle: {}, toggleStep: { _ in })
                        }
                    }
                }
                .padding(.horizontal, theme.spacing.l).padding(.bottom, theme.spacing.ml)
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if transcript == nil { ProgressView().controlSize(.small) }
                else if transcript?.rows.isEmpty == true { Text("Nothing to preview").foregroundStyle(.tertiary) }
            }
        }
        .task(id: result.id) {
            // Arrowing through the list shouldn't read every file it passes.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let path = s.summary.path else { return }
            let t = TranscriptModel(sessionID: s.summary.sessionID, fileURL: URL(fileURLWithPath: path))
            await t.refresh()
            guard !Task.isCancelled else { return }
            transcript = t
        }
    }

    @ViewBuilder private func addMenu(_ s: SearchableSession) -> some View {
        if search.app.activeWorkspaceID != nil {
            let target = search.importTarget(for: s)
            Menu {
                ForEach(search.targetSections) { section in
                    Button("Open in “\(section.name)”") { search.add(s, to: section) }
                }
                if case .newFolderSection = target {} else if let cwd = s.summary.cwd, !search.app.isScratchFolder(cwd) {
                    Divider()
                    Button("Open in New Section “\(URL(fileURLWithPath: cwd).lastPathComponent)”") { search.addFolder(of: s) }
                        .help("The folder gets its own Section in this Workspace; its other Sessions stay out")
                }
            } label: {
                Text(search.importLabel(target))
            } primaryAction: {
                search.importDefault(s)
            }
            .menuStyle(.button)
            .buttonStyle(.washProminent)
            .fixedSize()
            .help("Opening a Session adds it to this Workspace (↩). The menu picks another Section.")
        }
    }

    private func details(_ s: SearchableSession) -> String {
        var parts: [String] = [search.location(s)]
        if let original = search.originalOf[s.id] {
            parts.append("fork of “\(original.displayName)”, \(original.lastActivityAt.map { RelativeTime.short($0) } ?? "")")
        }
        if let cwd = s.summary.cwd { parts.append((cwd as NSString).abbreviatingWithTildeInPath) }
        if let branch = s.summary.gitBranch, !branch.isEmpty, branch != "HEAD" { parts.append(branch) }
        if let t = s.summary.lastActivityAt { parts.append(t.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }
}
