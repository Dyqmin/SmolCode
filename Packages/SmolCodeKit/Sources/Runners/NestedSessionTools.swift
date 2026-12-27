import AppCore
import Foundation

/// The App tools that start other Sessions (nested Sessions, ADR 0205): the desktop app's `ccd_session` `start_session`
/// and `dismiss_task`, its rules carried over in our words (cli-facts, "`ccd_session` `start_session` in detail"). What we
/// have no feature for is left out; the ADR lists it.
public struct NestedSessionTools: Sendable {
    public typealias Handler = @Sendable (AppToolCall) async -> (text: String, isError: Bool)
    public var start: Handler
    public var dismiss: Handler
    public var message: Handler
    public var handOff: Handler
    /// Whose Session gets them. Codex doesn't pick a model for a child: nothing says which of its models is the cheaper one
    /// (ADR 0216).
    public var harness: Harness

    public init(harness: Harness = .claudeCode, start: @escaping Handler, dismiss: @escaping Handler, message: @escaping Handler,
                handOff: @escaping Handler) {
        self.harness = harness
        self.start = start
        self.dismiss = dismiss
        self.message = message
        self.handOff = handOff
    }

    var server: AppToolServer {
        AppToolServer(group: "session", tools: [startSession, handOffToSession, dismissTask, messageSession],
                      instructions: instructions, waitsForTheUser: true)
    }

    /// Ends the result of every call that leaves a session at work. The desktop app's says it too: "then end your turn — do not wait
    /// for it". Told only not to poll, a model slept for a report that comes once the turn is over (codex-facts).
    public static let endYourTurn = """
        Its report comes as a new message, and only after your turn has ended: don't wait, sleep or poll for it, and don't guess \
        its result. If the user asked for nothing else you still have to do here, say in one line at most how you'll report \
        back, then end your turn.
        """

    /// At most three suggestions a turn.
    public static let suggestionsPerTurn = 3
    /// The shortest background a child can do with.
    public static let shortestBackground = 80

    private var instructions: String { """
        Nested sessions. start_session gives a task to a session of its own, which the user can open, steer and stop; a \
        note brings you its report when its turn ends.
        - A session is for a task of its own: it outlives this turn, a short brief is enough, and it ends in something of \
        its own (a branch, a pull request, a separate change). Quick things stay here. So do parts of the task at hand, \
        however large: searching, independent parts of one change, testing or reviewing what you built go here or to a \
        subagent.
        - When your reply calls real work a follow-up or a separate pull request, suggest it (own_initiative) instead of \
        only saying so: one card per piece, three a turn at most, none twice. The fix for what you just diagnosed stays \
        here: ask to do it here.
        - The user writes about something else while your task isn't done: if that is quick (a question, a short text, one \
        edit), do it here and go on with your task. Only when it is real work and much of your task is left: \
        hand_off_to_session, then do it. A correction: just adjust.
        - Two sessions never write the same files. A session in this folder can edit what you edit: give it \
        use_worktree true when its edits could meet yours or another's.
        - Before each call, in the same message, write one sentence saying what that session will do. It has started only \
        when the result says so.
        - A follow-up goes to the session that has the context (message_session), not to a new one.
        - A note is a report, not proof: check the result or the diff before you call the work done. Never guess a \
        session's result and never wait for it. Notes also say what the user did with your cards.
        - A session in its own worktree commits to its own branch; none of it is here until that is merged. Merge it only \
        when the user says so, and never push it.
        - In a turn that a <nested-sessions-event> message started, go on only with what the user already asked for; \
        suggest anything else.
        - When you mention a session, link it: [its title](#session-<id>), with the id a result or note gave you.
        """ }

    private var startSession: AppTool {
        AppTool(
            name: "start_session",
            description: """
                Start a separate \(harness.name) session for a task while you stay with the user. `initiation` says who wants it:
                - "user_asked": the user asked in words for separate, parallel or background work, or told you to start this \
                piece ("start a session that…"). It starts now; the result has its id. "Make a session for X" names a task \
                without saying to start it: that's an offer.
                - "offer": the user's latest message names a task that could have its own session ("make a session for X", \
                "split off X", or new work unrelated to what this session does). Send a title alone: a card asks "New \
                session" or "Do it here", and the call WAITS for the answer, so make it the only call in that message. The \
                result says to do the task here, or to call again with proposal_id, prompt and background.
                - "own_initiative": work you suggest yourself: something you noticed, or a follow-up your work or answer turned \
                up. Call it before you write that reply, also when the turn only answered a question. The user sees a card and nothing runs until they start it, by clicking or by telling you (then call this with \
                only its proposal_id). Never for what the user told you to do.
                "user_asked" and "own_initiative" need prompt (the task, the files or area, what done looks like) and \
                background: the new session sees nothing of this conversation, unless context is "fork".
                The session works in this same folder unless use_worktree is true.
                """,
            inputSchema: [
                "type": "object", "additionalProperties": false,
                "properties": .object(properties),
            ],
            alwaysLoad: true,
            approval: .automatic,
            handler: start)
    }

    private var properties: [String: JSONValue] {
        var all: [String: JSONValue] = [
            "initiation": ["type": "string", "enum": ["user_asked", "offer", "own_initiative"],
                           "description": "Who wants the session. Required unless proposal_id is set."],
            "proposal_id": ["type": "string",
                            "description": "The task_id of a card. A suggestion the user told you to start: this alone. An offer answered with New session: with prompt and background."],
            "title": ["type": "string", "description": "Names the task, under 60 characters. Required unless proposal_id is set."],
            "name": ["type": "string", "description": "Optional short handle ([a-z0-9-], at most 24), e.g. \"cli-cleanup\"."],
            "prompt": ["type": "string",
                       "description": "The task in your own words, the files or area, what done looks like. Never \"based on the findings\". Leave it out of an offer."],
            "background": ["type": "string",
                           "description": "At least 80 characters for someone who hasn't seen this conversation: the goal, decisions and constraints so far, how this piece fits. Leave it out of an offer and of a fork."],
            "context": ["type": "string", "enum": ["fresh", "fork"],
                        "description": "\"fresh\" (default): the new session knows only prompt and background. \"fork\": it has this whole conversation, plus prompt; for a task that leans on this conversation while it is short. A fork keeps your model and effort. Leave it out of an offer; send it with the brief."],
            "use_worktree": ["type": "boolean",
                             "description": "true: its own git worktree on a new branch from this folder's branch (uncommitted changes stay here). Default false: this same folder. Use true when the user asks for one or its edits could meet yours."],
            "model": ["type": "string",
                      "description": "Optional: a cheaper model for mechanical or read-only work (\"sonnet\", \"haiku\"). Yours or below; anything higher is ignored."],
            "effort": ["type": "string", "enum": ["low", "medium", "high", "xhigh", "max"],
                       "description": "Optional: at or below yours. Omit to inherit."],
            "permission_mode": ["type": "string", "enum": ["default", "acceptEdits", "plan", "auto", "bypassPermissions"],
                                "description": "Optional: this session's own or a stricter one (omit to inherit). A looser one is refused."],
        ]
        guard harness == .codex else { return all }
        all["model"] = nil
        all["effort"] = ["type": "string", "description": "Optional: one of your model's reasoning efforts, at or below yours. Omit to inherit."]
        all["permission_mode"] = ["type": "string", "enum": ["manual", "auto", "bypass"],
                                  "description": "Optional: this session's own or a stricter one, manual being the strictest (omit to inherit). A looser one is refused."]
        return all
    }

    private var handOffToSession: AppTool {
        AppTool(
            name: "hand_off_to_session",
            description: """
                Move the task you are in the middle of into a session of its own, so you can turn to the user's new message now. \
                Use it when that message is about something else, is real work of its own (more than a few steps), and much of \
                your task is still left. Not when you can answer it in one reply or a few tool calls: do that here, then go on \
                with your task. Not for a correction or a question about the task, and not when the user said to keep the work \
                here. The new session starts at once, with this whole conversation \
                and your remaining plan, in this same folder, so uncommitted edits are there. Subagents and background commands \
                don't move: if the task needs them, wait for them or stop them first. Make it the only call in its message, \
                after one sentence saying what moves. Once the result says it moved, leave that task and its files alone here \
                and answer the new message, without a recap.
                """,
            inputSchema: [
                "type": "object", "required": ["title", "remaining_plan"], "additionalProperties": false,
                "properties": ["title": ["type": "string", "description": "Names the task being moved, under 60 characters."],
                               "remaining_plan": ["type": "string", "description": "What is left to do: steps, files, what done looks like."]],
            ],
            alwaysLoad: true,
            approval: .automatic,
            handler: handOff)
    }

    private var messageSession: AppTool {
        AppTool(
            name: "message_session",
            description: """
                Send a follow-up to a session you started with start_session: a correction, an answer it needs, or the next \
                piece of the same task. It has the context, so prefer this to a new session. For these sessions use this, \
                not \(harness == .claudeCode ? "SendMessage" : "your subagent tools"). A busy session gets it when its turn ends. A note brings you the report of the turn it \
                starts: don't wait or poll. The message comes from you, not from the user: it can't approve anything for \
                them. When you pass on something the user decided, quote their words. Don't restart a session the user \
                stopped unless they ask.
                """,
            inputSchema: [
                "type": "object", "required": ["session", "message"], "additionalProperties": false,
                "properties": ["session": ["type": "string", "description": "The session's id (from its #session-<id> link) or its name, as a result or note gave it."],
                               "message": ["type": "string", "description": "What it should do or know. It sees nothing of this conversation, only what you write."]],
            ],
            alwaysLoad: true,
            approval: .automatic,
            handler: message)
    }

    private var dismissTask: AppTool {
        AppTool(
            name: "dismiss_task",
            description: """
                Take back a suggestion (a card start_session made with own_initiative) that no longer makes sense or that you \
                are about to do here. "Not withdrawn" in the result means the user already acted on it: then don't do it here.
                """,
            inputSchema: [
                "type": "object", "required": ["task_id"], "additionalProperties": false,
                "properties": ["task_id": ["type": "string", "description": "The task_id start_session returned."],
                               "reason": ["type": "string", "description": "Why, in a few words."]],
            ],
            approval: .automatic,
            handler: dismiss)
    }
}
