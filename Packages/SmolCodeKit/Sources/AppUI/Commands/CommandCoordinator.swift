import AppCore
import CommandSystem
import Foundation

/// What's typed in the composer, on its way to whoever does it: the harness, the terminal, or a feature of the app (commands.md).
@MainActor
final class CommandCoordinator {
    struct Needs {
        var folder: @MainActor (SessionID) -> URL?
        /// Opens the model Picker.
        var pickModel: @MainActor () -> Void
        /// The app's status line.
        var show: @MainActor (String) -> Void
    }

    private let harnesses: HarnessRegistry
    private let drafts: DraftStore
    private let commands: CommandsModel
    private let composer: ComposerStore
    private let shellCommands: ShellCommandStore
    private let connectors: ConnectorStore
    private let usage: UsageStore
    private let processes: RuntimeCoordinator
    private let prompts: PromptCoordinator
    private let terminals: TerminalCoordinator
    private let plans: PlanCoordinator
    private let sideChats: SideChatStore
    private let goalWork: GoalCoordinator
    private let needs: Needs

    init(harnesses: HarnessRegistry, drafts: DraftStore, commands: CommandsModel, composer: ComposerStore, shellCommands: ShellCommandStore,
         connectors: ConnectorStore, usage: UsageStore, processes: RuntimeCoordinator, prompts: PromptCoordinator, terminals: TerminalCoordinator,
         plans: PlanCoordinator, sideChats: SideChatStore, goalWork: GoalCoordinator, needs: Needs) {
        self.harnesses = harnesses
        self.drafts = drafts
        self.commands = commands
        self.composer = composer
        self.shellCommands = shellCommands
        self.connectors = connectors
        self.usage = usage
        self.processes = processes
        self.prompts = prompts
        self.terminals = terminals
        self.plans = plans
        self.sideChats = sideChats
        self.goalWork = goalWork
        self.needs = needs
    }

    /// Runs a command typed in the composer: `.prompt` handlers go to the Runner as a message, in the harness's spelling
    /// (it expands skills and custom commands itself); `.terminalFallback` runs it in the terminal,
    /// between turns only (ADR 0014).
    func run(_ entry: CommandEntry, args: String, in id: SessionID) async {
        let line = SlashCommandRules.serialize("/" + entry.name, args: args)
        // One picked before the Session's agent changed: the new one may have it too.
        guard harnesses.driver(of: id).commands(of: id).entries.contains(where: { $0.id == entry.id && $0.handler == entry.handler }) else {
            return await sendTyped(line, in: id)
        }
        commands.noteUsed(entry)
        switch entry.handler {
        case .prompt(let word): await prompts.send(SlashCommandRules.serialize(word, args: args), to: id)
        case .operation(let operation): await prompts.perform(operation, line, args: args, in: id, isDraft: drafts[id] != nil)
        case .terminalFallback: await terminals.run(line, in: id)
        case .intent(.switchModel):
            if args.isEmpty { needs.pickModel() } else { await harnesses.driver(of: id).pickModel(args, for: id) }
        case .nativeView(.context): await showContextReport(id)
        case .nativeView(.usage): await showUsageReport(id)
        case .nativeView(.mcp): connectors.editor = MCPEditorRequest(id: id)
        case .intent(.planMode): await plans.command(args, in: id)
        case .intent(.sideChat): await sideChats.btw(args, in: id)
        case .intent(.goal): await goalWork.command(args, in: id)
        case .intent, .nativeView: needs.show("Couldn't run /\(entry.name): not available yet.")
        }
    }

    /// Sends text that may start with `/name`: a known fallback command goes to the terminal; an unknown
    /// `/word` (no further slash, so not a path) goes to the terminal too (commands.md); anything else is a prompt.
    func sendTyped(_ text: String, in id: SessionID) async {
        drafts.setTask(text, for: id)
        if text.hasPrefix("/") {
            let driver = harnesses.driver(of: id)
            if let (entry, args) = SlashCommandRules.split(text, driver.commands(of: id)) { return await run(entry, args: args, in: id) }
            let token = text.dropFirst().prefix { !$0.isWhitespace }
            if driver.terminal != nil, !token.isEmpty, !token.contains("/") { return await terminals.run(text, in: id) }
        }
        // Finished `!` commands go with the prompt, in the TUI's tags (ADR 0068); diff comments in the
        // desktop app's format (ADR 0071).
        // Quotes go in front of the message in the desktop app's format (ADR 0110).
        // Code comments go before the message, also in the desktop app's format (ADR 0114).
        // Images go first, as image blocks (ADR 0170).
        let images = composer.takeImages(for: id)
        await prompts.send(shellCommands.take(into: composer.take(into: text, for: id, folder: needs.folder(id)), for: id), images: images, to: id)
    }

    // MARK: Native built-ins (M2 step 32)

    /// `/context`: the harness's own breakdown. Starts the Session's process if needed.
    func showContextReport(_ id: SessionID) async {
        guard let part = harnesses.driver(of: id).contextReport else {
            return needs.show("Couldn't read the context: not available for \(harnesses.harness(of: id).agentName) yet.")
        }
        do {
            usage.report = .context(try await part.contextReport(from: try await processes.start(id)))
        } catch {
            needs.show("Couldn't read the context: \((error as? HarnessRefusal)?.reason ?? "\(error)")")
        }
    }

    /// `/usage`: sent headless; the CLI answers with a synthetic message (no API call), shown natively.
    func showUsageReport(_ id: SessionID) async {
        usage.ask(id, of: harnesses.driver(of: id).accountKey(of: id))
        if await !prompts.send("/usage", to: id) { usage.stopWaiting(for: id) }
    }
}
