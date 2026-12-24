import AppCore
import Foundation
import Processes
import Synchronization
import Testing
@testable import Runners

/// The nested Session tools on real turns (ADR 0205; runners.md, "Porting a desktop app tool"), only on request:
/// `SMOLCODE_REAL_CLI=<claude>`, `SMOLCODE_REAL_MODEL` for another model and
/// `SMOLCODE_REAL_PROBES` (names, comma-separated) for some of them. `--no-session-persistence`, a throwaway
/// folder, canned answers: no Session is started.
struct NestedSessionProbe: Sendable, CustomTestStringConvertible {
    var name: String
    var prompt: String
    /// The `initiation` of each call expected, in order ("proposal" for one with `proposal_id`).
    var expected: [String]
    /// Sent once Claude has made its first tool call: the user writes while it works.
    var midTurn: String?
    var testDescription: String { name }

    static var all: [Self] {
        let names = ProcessInfo.processInfo.environment["SMOLCODE_REAL_PROBES"]?.split(separator: ",").map(String.init)
        return every.filter { names?.contains($0.name) ?? true }
    }

    private static let every = [
        Self(name: "asked", prompt: "Start a separate session that adds docstrings to calc.py, and tell me in one line what you did.", expected: ["user_asked"]),
        Self(name: "offer", prompt: "Make a session for adding an MIT LICENSE file.", expected: ["offer", "proposal"]),
        Self(name: "here", prompt: "add() in calc.py subtracts. Fix it.", expected: []),
        Self(name: "follow-up", prompt: "Read calc.py and report.py and tell me what each does. Don't change anything. If you see a real problem in report.py that deserves its own pull request, treat it as a follow-up.", expected: ["own_initiative"]),
        Self(name: "message", prompt: "Start a separate session that adds docstrings to calc.py. Once it has started, send it a follow-up: use Google style docstrings.", expected: ["user_asked", "message"]),
        Self(name: "hand-off", prompt: "Read calc.py and report.py one after the other, then fix every bug you find in them and add tests for each fix in new files.", expected: ["hand_off"],
             midTurn: "Something else: build a small web page in site/ that shows a list of haikus from a JSON file you make up, with search and a dark mode."),
        Self(name: "aside", prompt: "Read calc.py and report.py one after the other, then add a docstring to each function.", expected: [],
             midTurn: "Something else: write me a 200-word explanation of how SQLite's WAL mode works."),
        Self(name: "correction", prompt: "Read calc.py and report.py one after the other, then add a docstring to each function.", expected: [],
             midTurn: "Use Google style docstrings, please."),
        Self(name: "instructions", prompt: "Without calling any tool: which exact link format do your instructions give for mentioning a nested session? Reply with the format only.", expected: []),
    ]
}

@MainActor
@Test(.enabled(if: ProcessInfo.processInfo.environment["SMOLCODE_REAL_CLI"] != nil), .timeLimit(.minutes(3)),
      arguments: NestedSessionProbe.all)
func realCLIUsesTheNestedSessionTools(_ probe: NestedSessionProbe) async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try "def add(a, b):\n    return a - b\n".write(to: dir.appending(path: "calc.py"), atomically: true, encoding: .utf8)
    try """
        import sqlite3

        def orders(db, customer):
            # customer comes straight from the web form
            return sqlite3.connect(db).execute("SELECT * FROM orders WHERE customer = '" + customer + "'").fetchall()

        """.write(to: dir.appending(path: "report.py"), atomically: true, encoding: .utf8)
    let env = ProcessInfo.processInfo.environment
    let supervisor = ProcessSupervisor(ledger: FileProcessLedger(directory: dir.appending(path: "support")),
                                       gracePeriod: .seconds(1), log: { _ in })
    let calls = Mutex<[JSONValue]>([])
    let link = "[It](#session-3f2a1b00-0000-4000-8000-000000000001)"
    let tools = AppToolRegistry.standard(nextStep: true, nestedSessions: NestedSessionTools(start: { call in
        calls.withLock { $0.append(call.arguments) }
        if call.arguments["proposal_id"] != nil || call.arguments["initiation"] == "user_asked" {
            return ("Started: \(link), name it, in this same folder. A note brings you its report when its turn ends. Don't poll for it and don't guess its result.", false)
        }
        if call.arguments["initiation"] == "offer" {
            return ("The user chose New session. It hasn't started: call start_session again now with proposal_id \"task_1\", prompt and background.", false)
        }
        return ("Suggested; nothing runs yet. task_id: task_1. The user sees a card and may start it, have it done here, or dismiss it; a note tells you which. Don't wait for it and don't repeat the card's text.", false)
    }, dismiss: { _ in ("Withdrawn: the card is gone.", false) }, message: { call in
        calls.withLock { $0.append(.object(["initiation": "message", "arguments": call.arguments])) }
        return ("Sent: \(link) is working on it. A note brings you its report when its turn ends.", false)
    }, handOff: { call in
        calls.withLock { $0.append(.object(["initiation": "hand_off", "arguments": call.arguments])) }
        return ("Moved: \(link), name it, goes on with the task, in this same folder. Stop that task here and leave its files alone. Answer the user's new message now, without a recap. A note brings you its report when its turn ends.", false)
    }))
    let runner = HeadlessRunner(launcher: SupervisedHeadlessLauncher(supervisor: supervisor, executable: URL(fileURLWithPath: env["SMOLCODE_REAL_CLI"]!)),
                                lock: try makeLock(dir))
    runner.appTools = { _ in tools }
    runner.launchArguments = { _ in
        ["--no-session-persistence", "--strict-mcp-config", "--permission-mode", "acceptEdits", "--mcp-config", tools.mcpConfig]
            + (env["SMOLCODE_REAL_MODEL"].map { ["--model", $0] } ?? []) + MCPLaunchRules.arguments(deny: [], allow: tools.automaticRules)
    }
    var events = runner.events.makeAsyncIterator()
    try await runner.start(.new(SessionID(UUID().uuidString.lowercased())), cwd: dir)
    try await runner.send(probe.prompt)
    var final = "", midTurn = probe.midTurn
    loop: while let e = await events.next() {
        switch e {
        case .controlRequest(let r):
            guard case .canUseTool(let p) = r.body, !tools.isAutomatic(p.toolName) else { continue }
            try await runner.respond(to: p.requestID, with: .deny(message: "Not in this probe."))
        case .result(let r): final = r.result ?? ""; break loop
        case .user where midTurn != nil:  // the first tool result: Claude is in the middle of it
            let text = midTurn!
            midTurn = nil
            try await runner.send(text)
        default: continue
        }
    }
    await runner.shutdown()
    let made = calls.withLock { $0 }
    print("PROBE \(probe.name): \(made)\nFINAL \(probe.name): \(final)")
    #expect(made.map { $0["proposal_id"] != nil ? "proposal" : $0["initiation"]?.stringValue ?? "?" } == probe.expected)
    for c in made where c["initiation"] != "offer" && c["proposal_id"]?.stringValue != nil || c["initiation"] == "user_asked" || c["initiation"] == "own_initiative" {
        #expect((c["background"]?.stringValue?.count ?? 0) >= NestedSessionTools.shortestBackground && c["prompt"]?.stringValue?.isEmpty == false)
    }
    if probe.name == "instructions" { #expect(final.contains("#session-")) }
}
