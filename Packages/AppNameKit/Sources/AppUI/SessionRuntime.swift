import AppCore
import Foundation
import Processes
import ReadModel
import Runners

/// Finds the `claude` executable. A GUI app doesn't get the login shell's PATH, so known install locations
/// are checked as well. Resolving never spawns anything.
enum ClaudeExecutable {
    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        dirs += ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        for dir in dirs {
            let path = (dir as NSString).appendingPathComponent("claude")
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}

/// Process services shared by every Runner: the supervisor (process groups, Marker, Ledger) and the pool
/// (idle timeout, concurrency limit). Created lazily, so launching and browsing spawn nothing.
@MainActor
final class RunnerServices {
    let ledger: FileProcessLedger
    let supervisor: ProcessSupervisor
    let pool: RunnerPool
    /// The last reap/audit result, for the debug view.
    private(set) var lastAudit: String?
    private(set) var lastAuditAt: Date?
    let locks: FileSessionLock
    let executable: URL?

    init(support: URL) {
        ledger = FileProcessLedger(directory: support)
        supervisor = ProcessSupervisor(ledger: ledger)
        pool = RunnerPool()
        locks = FileSessionLock(locksDirectory: support.appending(path: "locks"))
        executable = ClaudeExecutable.locate()
    }

    /// Kills leftovers from a crash (start time checked), then audits for leaks. Run once at launch.
    func reapAndAudit() async -> String {
        let result: String
        do {
            let reaped = try await supervisor.reapOnLaunch()
            let leaks = try await supervisor.audit()
            result = "Reaped \(reaped.killed.count), skipped \(reaped.skipped.count) stale, killed \(leaks.count) leaked"
        } catch {
            result = "Reap/audit failed: \(error)"
        }
        lastAudit = result
        lastAuditAt = Date()
        return result
    }

    /// Runs the audit now (debug view button).
    func auditNow() async -> String {
        do {
            let leaks = try await supervisor.audit()
            lastAudit = "Killed \(leaks.count) leaked"
        } catch {
            lastAudit = "Audit failed: \(error)"
        }
        lastAuditAt = Date()
        return lastAudit ?? ""
    }
}

/// A row that exists only while a reply streams in (headless). It's replaced by the JSONL row with the same
/// `message.id` as soon as that lands, so nothing renders twice (ADR 0005, read-model.md).
struct InFlightMessage: Identifiable, Equatable, Sendable {
    var id: String              // api message id
    var text = ""
    var thinking = ""
    var tools: [String] = []    // tool names, in order
    var finished = false
}

/// The headless Runner of one Session as the UI sees it: state, in-flight rows, pending approvals.
@MainActor @Observable
final class SessionRuntime {
    let sessionID: SessionID
    let cwd: URL
    let runner: HeadlessRunner
    private(set) var state: RunnerState = .idle
    private(set) var inFlight: [InFlightMessage] = []
    /// Messages already in the JSONL: late stream events for them must not bring an in-flight row back (one
    /// API message is written as several lines, and deltas can trail the first one).
    @ObservationIgnored private var persistedIDs: Set<String> = []
    /// A prompt sent but not yet in the JSONL.
    private(set) var pendingPrompt: String?
    private(set) var pendingRequests: [ToolPermissionRequest] = []
    private(set) var initInfo: SystemInit?
    /// The permission mode the CLI reports (`system/init`, `system/status`): `plan`, `default`, `auto`, … (ADR 0072).
    private(set) var permissionMode: String?
    private(set) var lastResult: TurnResult?
    private(set) var failure: String?
    /// The Remote Control link's latest state (`bridge_state`); nil while it's off or the process is gone.
    private(set) var bridge: BridgeState?
    /// Set when a turn ended and the user hasn't looked yet (Attention: done, not reviewed).
    var unreviewed = false

    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Called with each init event (the command registry learns the real built-in list from it).
    @ObservationIgnored var onInit: ((SystemInit) -> Void)?
    /// Called with each turn result (the app learns context windows per model from it).
    @ObservationIgnored var onResult: ((TurnResult) -> Void)?
    /// Called with the text of a `<synthetic>` assistant message: the CLI's own reply to a local command
    /// (`/usage`, `/context`, `/model`), which makes no API call.
    @ObservationIgnored var onSyntheticText: ((String) -> Void)?
    /// Called with each `rate_limit_event` payload (the plan's five-hour and weekly use).
    @ObservationIgnored var onRateLimit: ((JSONValue) -> Void)?
    /// Called with each permission mode the CLI reports (ADR 0072).
    @ObservationIgnored var onPermissionMode: ((String) -> Void)?
    @ObservationIgnored private var promptRowsAtSend = 0

    var capabilities: StrategyCapabilities { runner.capabilities }
    var isTurnActive: Bool { state == .running || state == .awaitingApproval }

    init(sessionID: SessionID, cwd: URL, runner: HeadlessRunner) {
        self.sessionID = sessionID
        self.cwd = cwd
        self.runner = runner
        let states = runner.state
        let events = runner.events
        tasks.append(Task { [weak self] in
            for await s in states { self?.apply(state: s) }
        })
        tasks.append(Task { [weak self] in
            for await e in events { self?.apply(event: e) }
        })
    }

    func stopObserving() { tasks.forEach { $0.cancel() } }

    // MARK: Intents

    func send(_ prompt: String, promptRows: Int) async {
        pendingPrompt = prompt
        promptRowsAtSend = promptRows
        failure = nil
        do { try await runner.send(prompt) } catch {
            failure = "Couldn't send: \(error)"
            pendingPrompt = nil
        }
    }

    func interrupt() async {
        do { try await runner.interrupt() } catch { failure = "Couldn't interrupt: \(error)" }
    }

    func respond(_ request: ToolPermissionRequest, _ decision: PermissionDecision) async {
        do {
            try await runner.respond(to: request.requestID, with: decision)
            pendingRequests.removeAll { $0.requestID == request.requestID }
        } catch {
            failure = "Couldn't answer: \(error)"
        }
    }

    // MARK: Reconciling with the JSONL

    /// Drops in-flight rows whose message is now in the transcript, and the pending prompt once a new prompt
    /// row appeared. Called whenever the transcript outline changes.
    func reconcile(with rows: [TranscriptRow]) {
        var persistedMessages = Set<String>()
        var promptCount = 0
        for row in rows {
            switch row {
            case .assistantMessage(let id, _): persistedMessages.insert(id)
            case .prompt, .shell: promptCount += 1
            default: break
            }
        }
        persistedIDs.formUnion(persistedMessages)
        let before = inFlight.count
        inFlight.removeAll { persistedMessages.contains($0.id) || ($0.finished && $0.text.isEmpty && $0.thinking.isEmpty) }
        if inFlight.count != before || pendingPrompt != nil, promptCount > promptRowsAtSend { pendingPrompt = nil }
    }

    // MARK: Events

    private func apply(state s: RunnerState) {
        let wasActive = isTurnActive
        state = s
        if wasActive, !isTurnActive { unreviewed = true }
        if case .exited = s {
            if let f = runner.failure { failure = Self.describe(f) }
            pendingRequests = []
            bridge = nil
            permissionMode = nil
        }
    }

    private func apply(event e: HeadlessEvent) {
        switch e {
        case .initialized(let info):
            initInfo = info
            if let mode = info.permissionMode { permissionMode = mode; onPermissionMode?(mode) }
            onInit?(info)
        case .status(let status):
            if let mode = status.permissionMode { permissionMode = mode; onPermissionMode?(mode) }
        case .streamEvent(let ev):
            guard ev.parentToolUseID == nil, let id = ev.apiMessageID else { return }  // subagent streams stay hidden
            var msg = inFlight.first { $0.id == id } ?? InFlightMessage(id: id)
            switch ev.kind {
            case .textDelta(_, let t): msg.text += t
            case .thinkingDelta(_, let t): msg.thinking += t
            case .contentBlockStart(_, "tool_use"): break
            case .messageStop: msg.finished = true
            default: break
            }
            upsert(msg)
        case .assistant(let m):
            if m.message["model"]?.stringValue == "<synthetic>" {
                let text = m.contentBlocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                if !text.isEmpty { onSyntheticText?(text) }
            }
            guard m.parentToolUseID == nil, let id = m.messageID else { return }
            var msg = inFlight.first { $0.id == id } ?? InFlightMessage(id: id)
            for block in m.contentBlocks where block["type"]?.stringValue == "tool_use" {
                if let name = block["name"]?.stringValue, !msg.tools.contains(name) { msg.tools.append(name) }
            }
            upsert(msg)
        case .controlRequest(let req):
            if case .canUseTool(let tool) = req.body, !pendingRequests.contains(where: { $0.requestID == tool.requestID }) {
                pendingRequests.append(tool)
            }
        case .rateLimit(let info):
            onRateLimit?(info)
        case .bridgeState(let b):
            bridge = b
        case .controlCancel(let id):
            // Answered elsewhere (claude.ai or the phone): the approval card goes away.
            pendingRequests.removeAll { $0.requestID == id }
        case .result(let r):
            lastResult = r
            onResult?(r)
            for i in inFlight.indices { inFlight[i].finished = true }
        default:
            break
        }
    }

    /// Drops in-flight rows (a rewind: the process that streamed them is gone, and so is their branch).
    func clearInFlight() {
        inFlight = []
        pendingPrompt = nil
    }

    private func upsert(_ msg: InFlightMessage) {
        guard !persistedIDs.contains(msg.id) else { return }
        if let i = inFlight.firstIndex(where: { $0.id == msg.id }) { inFlight[i] = msg } else { inFlight.append(msg) }
    }

    static func describe(_ f: HeadlessFailure) -> String {
        switch f {
        case .permissionPromptToolRejected:
            "This claude version rejected --permission-prompt-tool, so approvals can't be shown here. Use the terminal for this Session."
        default:
            "claude stopped: \(f)"
        }
    }
}
