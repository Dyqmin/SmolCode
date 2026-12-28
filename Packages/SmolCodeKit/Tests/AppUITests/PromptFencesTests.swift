import Testing
@testable import AppUI
import ReadModel

struct PromptFencesTests {
    @Test func fencedCodeSplitsOut() {
        let text = "and you can remove that comment\n\n```\n// a\n        // b\n```\n\nit does not bring any value."
        #expect(PromptFences.split(text) == [.text("and you can remove that comment"), .code("// a\n        // b"),
                                             .text("it does not bring any value.")])
        #expect(PromptFences.split("plain") == [.text("plain")])
        #expect(PromptFences.split("x\n```swift\nlet a = 1") == [.text("x"), .code("let a = 1")])
    }
}

@MainActor
struct StepGroupTitleTests {
    @Test func oneEditNamesItsFileAndFailuresAndBlocksShowAsBadges() {
        let steps = [ToolStep(name: "Bash", toolUseID: "b", callOffset: 0, resultOffset: 1),
                     ToolStep(name: "Write", toolUseID: "w", callOffset: 2, resultOffset: 3)]
        var write = RowContent.StepContent(name: "Write", detail: "", result: "File created successfully", isError: false,
                                           changedFile: "/x/analyze-chunks.mjs")
        write.added = 69
        write.created = true
        let bash = RowContent.StepContent(name: "Bash", detail: "ls", result: "boom", isError: true)
        #expect(TranscriptRowDecoder.title(steps, [bash, write], markFailures: false) == "Ran a command, created analyze-chunks.mjs")
        #expect(TranscriptRowView.badge([bash, write])! == ("1 failed", true))
        #expect(TranscriptRowView.diff([bash, write])! == (69, 0))
        let blocked = RowContent.StepContent(name: "Bash", detail: "gh", result: nil, isError: false, stop: .blocked(reason: "Unauthorized Access"))
        #expect(TranscriptRowView.badge([blocked])! == ("Blocked", false))
    }

    @Test func autoModeDenialReadsAsBlocked() {
        let text = "Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Unauthorized Access]. If you have other tasks"
        #expect(Interruption.toolStop(text) == .blocked(reason: "Unauthorized Access"))
    }
}

struct PullRequestLinkTextTests {
    @Test func bareURLsReadAsReferencesAndTitlesFollowReferences() {
        let ref = PullRequestRef(repository: "acme/webapp", number: 1, url: "https://github.com/acme/webapp/pull/1")
        let titled = PullRequestDirectory.Info(ref: ref, title: "feat: add it", state: "draft")
        #expect(PullRequestDirectory.linkText("https://github.com/acme/webapp/pull/1", ref: ref, info: nil) == "acme/webapp#1")
        #expect(PullRequestDirectory.linkText("acme/webapp#1", ref: ref, info: titled) == "acme/webapp#1 · feat: add it")
        #expect(PullRequestDirectory.linkText("the PR", ref: ref, info: titled) == "the PR")
    }
}
