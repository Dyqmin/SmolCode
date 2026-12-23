import AppCore
import AppKit
import Observation
import Processes
import SwiftTerm
import SwiftUI

/// A plain shell in a terminal, for the side pane's Terminal tabs (ADR 0197): the user's login shell in a PTY, in a
/// Session's folder. Not a Runner: no `claude`, no Session lock, no idle timeout, not counted by the pool. It's
/// spawned through the supervisor under an ID of its own (Marker, Ledger, process group), like `!` commands.
///
/// It owns its terminal view, as `EmbeddedTerminalRunner` does, so the shell and its scrollback go on while nothing
/// shows them. Output is never parsed.
@MainActor @Observable
public final class ShellTerminal: Identifiable {
    public enum State: Equatable {
        /// Waits for its view to have a size, so the first prompt is written at the right width.
        case waiting
        case running
        /// The shell couldn't start, or failed at once: why.
        case failed(String)
        case ended
    }

    public typealias Launch = @Sendable (_ columns: UInt16, _ rows: UInt16) async throws -> any TerminalConnection

    /// No transcript keeps what a shell printed, so more than the TUI's 2,000.
    public static let scrollbackLines = 5_000
    /// A shell that fails within this keeps its tab, to show why.
    static let startupFailure: Duration = .seconds(2)

    /// The supervisor's key (never a real Session ID).
    public nonisolated let id: SessionID
    public let folder: URL
    public private(set) var state: State = .waiting
    /// Its tab was closed: the shell is being stopped.
    public private(set) var isClosed = false
    /// The shell ended by itself (`exit`, ⌃D).
    @ObservationIgnored public var onEnd: () -> Void = {}

    @ObservationIgnored let view: TerminalView
    @ObservationIgnored private let bridge = TerminalBridge()
    @ObservationIgnored private let launch: Launch
    @ObservationIgnored private var connection: (any TerminalConnection)?
    @ObservationIgnored private var run: Task<Void, Never>?
    /// The keyboard was asked for before the view was in a window.
    @ObservationIgnored private var wantsFocus = false
    @ObservationIgnored private var look: ShellTerminalLook?

    public nonisolated static func processID() -> SessionID { SessionID("terminal-" + UUID().uuidString.lowercased()) }

    public init(id: SessionID = ShellTerminal.processID(), folder: URL, launch: @escaping Launch) {
        self.id = id
        self.folder = folder
        self.launch = launch
        var options = TerminalOptions.default
        options.scrollback = Self.scrollbackLines
        view = TerminalView(frame: .zero, font: nil, options: options)
        view.optionAsMetaKey = false  // Option types characters, as in the embedded terminal
        view.terminalDelegate = bridge
        bridge.onInput = { [weak self] in self?.connection?.write($0) }
        bridge.onResize = { [weak self] in self?.connection?.resize(columns: $0, rows: $1) }
    }

    /// The user's shell as a login shell, as Terminal.app starts it: it reads its own startup files, so there's no
    /// need to wait for the app to read `PATH` (ADR 0171). `account`: so a `claude` typed here uses the Session's Account.
    public convenience init(folder: URL, supervisor: ProcessSupervisor, account: [String: String],
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        let id = Self.processID()
        self.init(id: id, folder: folder) { columns, rows in
            let request = SpawnRequest(executable: URL(fileURLWithPath: LoginShellEnvironment.shell(environment)),
                                       arguments: ["-l"], environment: TerminalEnvironment.prepare(environment),
                                       addedEnvironment: account, workingDirectory: folder, session: id,
                                       io: .pty(columns: columns, rows: rows))
            return ProcessTerminalConnection(process: try await supervisor.start(request), supervisor: supervisor,
                                             hangUpGrace: .seconds(1))
        }
    }

    /// Whether something other than the shell itself is in the foreground (a server, an editor).
    public var runsProgram: Bool { connection?.runsProgram ?? false }

    /// Starts the shell, once.
    func start() {
        guard run == nil, !isClosed else { return }
        let size = view.terminalDimensions
        run = Task { await self.run(columns: UInt16(clamping: max(size.cols, 2)), rows: UInt16(clamping: max(size.rows, 1))) }
    }

    private func run(columns: UInt16, rows: UInt16) async {
        let connection: any TerminalConnection
        do { connection = try await launch(columns, rows) } catch {
            state = .failed("Couldn't start the shell: \(error)")
            return
        }
        guard !isClosed else { await connection.terminate(); return }  // closed while it was starting
        self.connection = connection
        state = .running
        // The view may have got another size meanwhile.
        let size = view.terminalDimensions
        if size.cols > 1, size.rows > 0, size.cols != Int(columns) || size.rows != Int(rows) {
            connection.resize(columns: UInt16(clamping: size.cols), rows: UInt16(clamping: size.rows))
        }
        let started = ContinuousClock.now
        for await chunk in connection.output { view.feed(byteArray: chunk[...]) }
        let status = await connection.waitForExit()
        self.connection = nil
        guard !isClosed else { return }
        if status != .exited(code: 0), ContinuousClock.now - started < Self.startupFailure {
            state = .failed("The shell ended as soon as it started (\(Self.describe(status))).")
        } else {
            state = .ended
            onEnd()
        }
    }

    private static func describe(_ status: ExitStatus?) -> String {
        switch status {
        case .exited(let code): "exit status \(code)"
        case .signaled(let signal): "signal \(signal)"
        case nil: "unknown status"
        }
    }

    /// Hangs up (SIGHUP, as closing a terminal window does), then stops what's left of the shell's group.
    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        await connection?.terminate()
    }

    /// Gives the terminal the keyboard, now or once it's in a window.
    public func focus() {
        guard view.window != nil else { wantsFocus = true; return }
        DispatchQueue.main.async { [view] in view.window?.makeFirstResponder(view) }
    }

    fileprivate func takeFocusRequest() -> Bool {
        defer { wantsFocus = false }
        return wantsFocus
    }

    private static func color(_ c: NSColor) -> SwiftTerm.Color {
        let c = c.usingColorSpace(.sRGB) ?? c
        func part(_ v: CGFloat) -> UInt16 { UInt16((min(max(v, 0), 1) * 65535).rounded()) }
        return SwiftTerm.Color(red: part(c.redComponent), green: part(c.greenComponent), blue: part(c.blueComponent))
    }

    fileprivate func apply(_ new: ShellTerminalLook) {
        guard new != look else { return }
        look = new
        view.font = new.font
        view.nativeForegroundColor = new.text
        view.nativeBackgroundColor = new.background
        view.caretColor = new.caret
        view.installColors(new.ansi.map(Self.color))
    }
}

/// The theme's part of a shell terminal.
public struct ShellTerminalLook: Equatable {
    var font: NSFont
    var text: NSColor
    var background: NSColor
    var caret: NSColor
    /// The 16 ANSI colors, black to white, then their bright forms.
    var ansi: [NSColor]

    public init(font: NSFont, text: NSColor, background: NSColor, caret: NSColor, ansi: [NSColor]) {
        self.font = font
        self.text = text
        self.background = background
        self.caret = caret
        self.ansi = ansi
    }
}

/// Shows a `ShellTerminal`, which starts its shell once it has a size here. It takes the keyboard only when asked
/// (`ShellTerminal.focus`): choosing a Session that has a terminal leaves it to the composer. When it stops showing it
/// gives the keyboard up, so nothing is typed into a terminal nobody sees.
public struct ShellTerminalSurface: NSViewRepresentable {
    let terminal: ShellTerminal
    let look: ShellTerminalLook
    let shown: Bool
    let onKeyboardGivenUp: () -> Void

    public init(terminal: ShellTerminal, look: ShellTerminalLook, shown: Bool, onKeyboardGivenUp: @escaping () -> Void) {
        self.terminal = terminal
        self.look = look
        self.shown = shown
        self.onKeyboardGivenUp = onKeyboardGivenUp
    }

    public func makeNSView(context: Context) -> TerminalContainerView { TerminalContainerView() }

    public func updateNSView(_ container: TerminalContainerView, context: Context) {
        terminal.apply(look)
        container.takesFocus = { [weak terminal] in terminal?.takeFocusRequest() ?? false }
        container.onSized = { [weak terminal] in terminal?.start() }
        container.host(terminal.view)
        if !shown, let window = container.window, window.firstResponder === terminal.view {
            DispatchQueue.main.async { [weak view = terminal.view] in
                guard let view, window.firstResponder === view else { return }
                window.makeFirstResponder(nil)
                onKeyboardGivenUp()
            }
        }
    }

    public static func dismantleNSView(_ container: TerminalContainerView, coordinator: ()) {
        container.host(nil)
    }
}
