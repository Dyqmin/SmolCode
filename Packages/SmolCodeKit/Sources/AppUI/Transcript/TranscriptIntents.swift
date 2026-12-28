import AppCore
import Foundation
import ReadModel
import Runners

/// What the transcript's action bars ask the app to do (ADR 0059).
struct TranscriptIntents {
    /// A fork keeping the conversation up to a line (nil: none of it, a new Session in the same folder), with
    /// an optional draft and its images for the composer.
    var fork: (_ at: String?, _ draft: String?, _ images: [ShownImage]) -> Void = { _, _, _ in }
    /// Rewind to before a prompt (asks first).
    var rewind: (TranscriptRow) -> Void = { _ in }
    /// Send an edited prompt: rewind to before it, then send the new text with its images.
    var sendEdit: (TranscriptRow, String) -> Void = { _, _ in }
    /// Rewind and Edit need the Session idle and headless.
    var canRewind = false
    /// Calls back to open the editor, unless the message can't be edited.
    var startEdit: (TranscriptRow, @escaping () -> Void) -> Void = { $1() }
    /// `!` commands (ADR 0068).
    var stopShell: (UUID) -> Void = { _ in }
    var removeShell: (UUID) -> Void = { _ in }
    var rerunShell: (UUID) -> Void = { _ in }
    var rerunShellCommand: (String) -> Void = { _ in }
    var askShell: (UUID) -> Void = { _ in }
    /// Who the Session talks to, for texts.
    var agentName = Harness.claudeCode.agentName
    /// Proposed plans (ADR 0072).
    var openPlan: () -> Void = {}
    var planChoices: PlanChoices?
    var planComments: (ProposedPlan) -> Int = { _ in 0 }
    var answerPlan: (PlanAnswer, ProposedPlan) -> Void = { _, _ in }
    /// Side chat markers open their side chat (ADR 0074).
    var openSideChat: (SessionID) -> Void = { _ in }
    /// A fork's "Forked from" line opens the parent (ADR 0176).
    var openForkParent: (SessionID) -> Void = { _ in }
    /// Nested Sessions' rows read and change the app's own state (ADR 0205).
    weak var app: AppModel?
    /// A reply's right-click menu (ADR 0110); nil leaves the item out.
    var quote: ((String) -> Void)? = nil
    var askInSideChat: ((String) -> Void)? = nil
    /// A link in a reply to a file in the Session's folder opens it (ADR 0141); false: the system opens it.
    var openLink: (URL) -> Bool = { _ in false }
    var linkedFile: (URL) -> String? = { _ in nil }
    var fileAction: (String, FileMentionAction) -> Void = { _, _ in }
}
