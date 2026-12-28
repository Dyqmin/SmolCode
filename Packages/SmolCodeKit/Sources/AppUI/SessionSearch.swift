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
        case .all: "All Workspaces"
        }
    }

    /// ⇥ cycles This Workspace → All Workspaces → Unsorted (ADR 0094).
    var next: SessionSearchScope {
        switch self {
        case .workspace: .all
        case .all: .unsorted
        case .unsorted: .workspace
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
    /// A cancelled one may stop early: its answer isn't used.
    static func rank(_ sessions: [SearchableSession], query: String, label: (SearchableSession) -> String,
                     promptHits: [PromptHit]) -> [SessionSearchResult] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return sessions.map { SessionSearchResult(session: $0) } }  // most recent first
        let words = q.split(whereSeparator: \.isWhitespace).map(String.init)
        var scored: [(SessionSearchResult, Int, Int)] = []
        var seen = Set<String>()
        for (index, s) in sessions.enumerated() {
            if Task.isCancelled { return [] }
            let own = s.summary.title ?? s.summary.firstPrompt ?? ""
            let name = s.summary.name ?? own
            let folder = s.summary.cwd.map { ($0 as NSString).lastPathComponent } ?? ""  // a file URL looks at the disk
            let others = [folder, s.summary.gitBranch ?? "", label(s), s.summary.name == nil ? "" : own].joined(separator: " ")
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

/// What one Session search presentation searches, read once when it opens.
struct SessionSearchLibrary: Sendable {
    var sessions: [SearchableSession] = []
    var sections: [Int64: SectionRecord] = [:]
    var workspaceNames: [Int64: String] = [:]
    /// Fork → its original, across all Sessions (ADR 0039), to mark forks in the list and preview.
    var originalOf: [String: SessionSummary] = [:]
    var unsortedCount = 0

    init() {}

    init(sessions: [SearchableSession], sections all: [SectionRecord], workspaceNames: [Int64: String]) {
        self.sessions = sessions
        self.workspaceNames = workspaceNames
        sections = Dictionary(all.compactMap { s in s.id.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        for family in ForkFamilies.group(sessions.map(\.summary)) {
            for fork in family.forks { originalOf[fork.id] = family.session }
        }
        unsortedCount = sessions.count { $0.workspaceId == nil }
    }

    /// "Client Acme › storefront", or "Unsorted".
    func location(_ s: SearchableSession) -> String {
        guard let ws = s.workspaceId else { return "Unsorted" }
        let section = s.sectionId.flatMap { sections[$0]?.name }
        return [workspaceNames[ws], section].compactMap { $0 }.joined(separator: " › ")
    }

    func sessions(in scope: SessionSearchScope, workspace: Int64?) -> [SearchableSession] {
        switch scope {
        case .workspace: sessions.filter { $0.workspaceId != nil && $0.workspaceId == workspace }
        case .unsorted: sessions.filter { $0.workspaceId == nil }
        case .all: sessions
        }
    }
}

/// State of one Session search presentation. The database is read and the Sessions ranked off the main actor; until a
/// query's results are in, the last ones stay on screen, and Return and the arrow keys wait for the new ones.
@MainActor @Observable
final class SessionSearchModel {
    var scope: SessionSearchScope { didSet { if scope != oldValue { refresh() } } }
    var query = "" { didSet { if query != oldValue { refresh() } } }
    private(set) var results: [SessionSearchResult] = []
    /// The query `results` belong to; nil until the first ones are in.
    private(set) var shownQuery: String?
    private(set) var library = SessionSearchLibrary()
    var highlighted: String?

    @ObservationIgnored let app: AppModel
    @ObservationIgnored private var loading: Task<SessionSearchLibrary, Never>?
    @ObservationIgnored private let latest = LatestQuery<(SessionSearchLibrary, [SessionSearchResult])>()
    /// Keys pressed before the current query's results are in.
    @ObservationIgnored private var movesWhenReady: [Int] = []
    @ObservationIgnored private var opensWhenReady = false

    /// Reads nothing until `refresh`: SwiftUI makes one each time it evaluates the sheet, and keeps the first.
    init(app: AppModel, scope: SessionSearchScope) {
        self.app = app
        self.scope = scope
    }

    var sessions: [SearchableSession] { library.sessions }
    var sections: [Int64: SectionRecord] { library.sections }
    var originalOf: [String: SessionSummary] { library.originalOf }

    private func load() -> Task<SessionSearchLibrary, Never> {
        if let loading { return loading }
        let db = app.store.db
        let names = Dictionary(app.workspaces.sidebar.workspaces.compactMap { w in w.id.map { ($0, w.name) } }, uniquingKeysWith: { a, _ in a })
        let task = Task.detached(priority: .userInitiated) {
            let sessions = (try? await db.read { try SessionIndexStore.searchableSessions($0) }) ?? []
            let sections = (try? await db.read { try SessionIndexStore.allSections($0) }) ?? []
            return SessionSearchLibrary(sessions: sessions, sections: sections, workspaceNames: names)
        }
        loading = task
        return task
    }

    func refresh() {
        movesWhenReady = []
        opensWhenReady = false
        let (query, scope, workspace, db, loading) = (query, scope, app.workspaces.currentID, app.store.db, load())
        latest.run {
            let library = await loading.value
            let pool = library.sessions(in: scope, workspace: workspace)
            var hits: [PromptHit] = []
            if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                let ids = Set(pool.map(\.id))
                hits = ((try? await db.read { try SessionIndexStore.searchPrompts($0, query, limit: 300) }) ?? []).filter { ids.contains($0.sessionId) }
            }
            return (library, SessionSearchRanking.rank(pool, query: query, label: library.location, promptHits: hits))
        } then: { [weak self] library, results in
            self?.show(library, results, of: query)
        }
    }

    private func show(_ library: SessionSearchLibrary, _ results: [SessionSearchResult], of query: String) {
        if shownQuery == nil { self.library = library }
        self.results = results
        shownQuery = query
        if highlighted == nil || !results.contains(where: { $0.id == highlighted }) { highlighted = results.first?.id }
        // One by one, not their sum: each stops at the ends of the list.
        for delta in movesWhenReady { move(delta) }
        movesWhenReady = []
        if opensWhenReady { openHighlighted() }
        opensWhenReady = false
    }

    /// Returns once the results are the current query's (tests).
    func settled() async { await latest.settled() }

    /// The dialog closes: a Return still waiting for its results opens nothing.
    func cancel() { latest.cancel() }

    var highlightedResult: SessionSearchResult? { results.first { $0.id == highlighted } }

    func move(_ delta: Int) {
        guard !latest.isPending else { movesWhenReady.append(delta); return }
        guard !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == highlighted } ?? 0
        highlighted = results[max(0, min(results.count - 1, i + delta))].id
    }

    /// Return: opens the highlighted result of the current query, once it's in. False: there's none.
    @discardableResult
    func openHighlighted() -> Bool {
        guard !latest.isPending else { opensWhenReady = true; return true }
        guard let r = highlightedResult else { return false }
        open(r.session)
        return true
    }

    func location(_ s: SearchableSession) -> String { library.location(s) }

    /// The current Workspace's Sections, for "Add to".
    var targetSections: [SectionRecord] {
        sections.values.filter { $0.workspaceId == app.workspaces.currentID }.sorted { $0.sortOrder < $1.sortOrder }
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
        guard let cwd = s.summary.cwd.map(PathNormalizer.normalize), !app.drafts.isScratchFolder(cwd) else {
            if let existing = targetSections.first(where: { $0.kind == .custom && $0.name == DraftStore.noFolderSectionName }) {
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
        case .noFolder: "Open in “\(DraftStore.noFolderSectionName)”"
        }
    }

    /// Imports into the default target (opening an Unsorted Session, the button's main action).
    func importDefault(_ s: SearchableSession) {
        switch importTarget(for: s) {
        case .section(let section): add(s, to: section)
        case .newFolderSection: addFolder(of: s)
        case .noFolder:
            guard let ws = app.workspaces.currentID,
                  let section = try? app.store.customSection(named: DraftStore.noFolderSectionName, in: ws) else { return }
            add(s, to: section)
        }
    }

    /// Opens the Session; one in another Workspace switches the sidebar to that Workspace first. An Unsorted
    /// one is imported into this Workspace first, so it's in the sidebar like every open Session (ADR 0046).
    func open(_ s: SearchableSession) {
        if s.workspaceId == nil, app.workspaces.currentID != nil { importDefault(s); return }
        if let ws = s.workspaceId, ws != app.workspaces.currentID { app.workspaces.switchTo(ws) }
        app.select(s.summary.sessionID)
        app.sessionSearch = nil
    }

    /// Import: a manual move into one of this Workspace's Sections, then open it.
    func add(_ s: SearchableSession, to section: SectionRecord) {
        guard let id = section.id else { return }
        app.workspaces.moveSession(s.summary.sessionID, toSection: id)
        open(SearchableSession(summary: s.summary, workspaceId: section.workspaceId, sectionId: id))
    }

    /// Import into a new Section for the Session's folder: the folder becomes a repo of this Workspace (ADR
    /// 0049: its other Sessions stay Unsorted).
    func addFolder(of s: SearchableSession) {
        guard let cwd = s.summary.cwd.map(PathNormalizer.normalize), let ws = app.workspaces.currentID else { return }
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
            Hairline()
            HStack(spacing: 0) {
                list.frame(width: 360)
                Hairline(axis: .vertical)
                preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.02))
            }
        }
        .frame(width: 1000, height: 620)
        .onAppear { fieldFocused = true; search.refresh() }
        .onDisappear { search.cancel() }
    }

    /// The search field and the scope as a chrome button: ⇥ (or a click) moves to the next scope (ADR 0094).
    private var header: some View {
        SearchDialogBar {
            TextField("Search Sessions by name, folder, branch or anything you asked", text: $search.query)
                .textFieldStyle(.plain)
                .font(.ui(size: theme.type.ui))
                .focused($fieldFocused)
                .onKeyPress(.downArrow) { search.move(1); return .handled }
                .onKeyPress(.upArrow) { search.move(-1); return .handled }
                .onKeyPress(.escape) { search.cancel(); model.sessionSearch = nil; return .handled }
                .onKeyPress(.return, phases: .down) { _ in search.openHighlighted() ? .handled : .ignored }
        } trailing: {
            Button { search.scope = search.scope.next } label: {
                HStack(spacing: theme.spacing.s) {
                    Text(scopeLabel).lineLimit(1)
                    KeyCap("⇥")
                }
                .font(.ui(size: theme.type.uiSmall))
            }
            .buttonStyle(.chrome)
            .help("Switch scope: This Workspace, All Workspaces, Unsorted (⇥)")
        }
        .background(TabKeyMonitor { search.scope = search.scope.next; return true })
    }

    private var scopeLabel: String {
        switch search.scope {
        case .workspace: model.workspaces.current?.name ?? SessionSearchScope.workspace.title
        case .unsorted: search.shownQuery == nil ? "Unsorted" : "Unsorted (\(search.library.unsortedCount))"
        case .all: SessionSearchScope.all.title
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.spacing.xxs) {
                    ForEach(search.results) { r in
                        ResultRow(result: r, location: search.scope == .all ? search.location(r.session) : nil,
                                  forkOf: search.originalOf[r.id], highlighted: r.id == search.highlighted,
                                  query: search.shownQuery ?? "", state: model.attention.state(of: r.session.summary.sessionID))
                            .id(r.id)
                            .onTapGesture(count: 2) { search.open(r.session) }
                            .simultaneousGesture(TapGesture().onEnded { search.highlighted = r.id })
                    }
                }
                .padding(theme.spacing.s)
            }
            .overlay {
                if search.results.isEmpty, let query = search.shownQuery {
                    ContentUnavailableView(query.isEmpty ? "No Sessions here" : "No matches", systemImage: "magnifyingglass")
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
    var query = ""
    var state: AttentionState = .idle

    var body: some View {
        let s = result.session.summary
        VStack(alignment: .leading, spacing: theme.spacing.xs) {
            HStack(spacing: theme.spacing.s) {
                AttentionDot(state: state, size: 7)  // raw: the row's dot
                if forkOf != nil {
                    Image(systemName: "arrow.triangle.branch").font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textSecondary)
                        .accessibilityLabel("Fork")
                }
                HarnessIcon(harness: s.harness)
                Text(s.displayName).font(.ui(size: theme.type.ui + 0.5, weight: .medium)).foregroundStyle(.primary).lineLimit(1)  // raw: rows
                Spacer(minLength: 4)
                Text(location ?? s.lastActivityAt.map { RelativeTime.short($0) } ?? "")
                    .font(.ui(size: theme.type.uiCaption)).monospacedDigit().foregroundStyle(.textTertiary).lineLimit(1)
            }
            Group {
                if let prompt = result.matchedPrompt {
                    Text(SearchHighlight.attributed(String(prompt.prefix(220)), query: query))
                } else {
                    Text(meta(s, forkOf: forkOf))
                }
            }
            .font(.ui(size: theme.type.uiSmall)).foregroundStyle(.textSecondary).lineLimit(2)
            .padding(.leading, 7 + theme.spacing.s)  // raw: under the title, past the dot
        }
        .padding(.horizontal, theme.spacing.ml).padding(.vertical, theme.spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.radius.bubble, style: .continuous)
            .fill(highlighted ? AnyShapeStyle(Color.primary.opacity(0.1)) : AnyShapeStyle(.clear)))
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
            HStack(alignment: .top, spacing: theme.spacing.m) {
                VStack(alignment: .leading, spacing: theme.spacing.s) {
                    HStack(spacing: theme.spacing.m) {
                        Text(s.summary.displayName).font(.ui(size: theme.type.title, weight: .semibold)).lineLimit(1)
                        StatusPill(state: search.app.attention.state(of: s.summary.sessionID))
                    }
                    Text(details(s)).font(.uiMono(size: theme.type.uiCaption)).foregroundStyle(.textSecondary).lineLimit(2)
                }
                Spacer(minLength: theme.spacing.m)
                if s.workspaceId == nil, search.app.workspaces.currentID != nil {
                    addMenu(s)
                } else {
                    Button { search.open(s) } label: {
                        HStack(spacing: theme.spacing.s) { Text("Open"); Text("↵").opacity(0.6) }
                    }
                    .buttonStyle(.washProminent)
                    .help("Open this Session (↵)")
                }
            }
            .padding(.horizontal, theme.spacing.xl).padding(.top, theme.spacing.l).padding(.bottom, theme.spacing.ml)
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
                else if transcript?.rows.isEmpty == true { Text("Nothing to preview").foregroundStyle(.textTertiary) }
            }
            Hairline()
            HStack(spacing: theme.spacing.xs) {
                Text(s.summary.lastActivityAt.map { "Last active \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
                Spacer()
                KeyCap("↑↓"); Text("browse ·")
                KeyCap("↵"); Text("open ·")
                KeyCap("⇥"); Text("scope")
            }
            .font(.ui(size: theme.type.uiCaption)).foregroundStyle(.textTertiary)
            .padding(.horizontal, theme.spacing.xl).padding(.vertical, theme.spacing.m)
        }
        .task(id: result.id) {
            // Arrowing through the list shouldn't read every file it passes.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let path = s.summary.path else { return }
            let t = TranscriptModel(sessionID: s.summary.sessionID, fileURL: URL(fileURLWithPath: path))
            t.listsChangedFiles = false
            await t.refresh()
            guard !Task.isCancelled else { return }
            transcript = t
        }
    }

    @ViewBuilder private func addMenu(_ s: SearchableSession) -> some View {
        if search.app.workspaces.currentID != nil {
            let target = search.importTarget(for: s)
            Menu {
                ForEach(search.targetSections) { section in
                    Button("Open in “\(section.name)”") { search.add(s, to: section) }
                }
                if case .newFolderSection = target {} else if let cwd = s.summary.cwd, !search.app.drafts.isScratchFolder(cwd) {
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

/// The words of a query marked in a matched prompt: a light wash and medium weight, like the design's mark.
enum SearchHighlight {
    static func attributed(_ text: String, query: String) -> AttributedString {
        var out = AttributedString(text)
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.count >= 2 }
        for word in words {
            var searchStart = out.startIndex
            while searchStart < out.endIndex,
                  let range = out[searchStart...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                out[range].backgroundColor = Color.primary.opacity(0.16)
                out[range].foregroundColor = .primary
                searchStart = range.upperBound
            }
        }
        return out
    }
}

