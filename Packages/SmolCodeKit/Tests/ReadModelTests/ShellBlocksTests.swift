import Foundation
import Testing
@testable import ReadModel

struct ShellBlocksTests {
    @Test func formatAndSplitRoundTrip() {
        let runs = [ShellRun(command: "git status", stdout: "clean", stderr: ""),
                    ShellRun(command: "false", stdout: "", stderr: "boom", exitCode: 1)]
        let prompt = ShellBlocks.prompt("what now?", after: runs)
        #expect(prompt.hasPrefix("<bash-input>git status</bash-input>"))
        #expect(prompt.contains("<bash-exit-code>1</bash-exit-code>"))
        #expect(!prompt.contains("<bash-exit-code>0"))
        let (back, rest) = ShellBlocks.split(prompt)
        #expect(back.map(\.command) == ["git status", "false"])
        #expect(back[0].stdout == "clean" && back[1].stderr == "boom" && back[1].exitCode == 1)
        #expect(rest == "what now?")
        #expect(ShellBlocks.prompt("hi", after: []) == "hi")
        #expect(ShellBlocks.isOnlyShell(ShellBlocks.prompt("", after: runs)))
        #expect(!ShellBlocks.isOnlyShell(prompt) && !ShellBlocks.isOnlyShell("plain text"))
    }

    @Test func theTUIsTwoLinesMakeOneRun() {
        let input = "<bash-input>echo a &gt; b</bash-input>"
        let output = "<bash-stdout>a</bash-stdout><bash-stderr></bash-stderr>"
        #expect(ShellBlocks.isOnlyShell(input) && ShellBlocks.isOnlyShell(output))
        let runs = ShellBlocks.split(input + "\n" + output).runs
        #expect(runs == [ShellRun(command: "echo a > b", stdout: "a")])
        #expect(ShellBlocks.split(output).runs == [ShellRun(command: "", stdout: "a")])
    }

    @Test func longOutputKeepsItsStartAndEnd() {
        let s = String(repeating: "a", count: 100) + String(repeating: "b", count: 100)
        let c = ShellBlocks.clip(s, limit: 60)
        #expect(c.hasPrefix(String(repeating: "a", count: 40)) && c.hasSuffix(String(repeating: "b", count: 20)))
        #expect(c.contains("140 characters cut"))
        #expect(ShellBlocks.clip("short", limit: 60) == "short")
    }

    @Test func terminalCodesAreStripped() {
        #expect(ShellBlocks.stripANSI("\u{1B}[1;31mred\u{1B}[0m ok") == "red ok")
        #expect(ShellBlocks.stripANSI("\u{1B}]8;;https://x\u{07}link\u{1B}]8;;\u{07}") == "link")
        #expect(ShellBlocks.stripANSI("10%\r50%\r100%\ndone") == "100%\ndone")
    }

    @Test func outlineMakesShellRowsAndJoinsTheTUIsOutputLine() throws {
        func line(_ uuid: String, _ parent: String?, _ text: String) -> String {
            let p = parent.map { "\"\($0)\"" } ?? "null"
            let content = String(data: try! JSONEncoder().encode(text), encoding: .utf8)!
            return #"{"type":"user","uuid":"\#(uuid)","parentUuid":\#(p),"sessionId":"s","timestamp":"2026-11-29T10:00:00Z","message":{"role":"user","content":\#(content)}}"#
        }
        let lines = [
            line("u1", nil, "<bash-input>ls</bash-input>"),
            line("u2", "u1", "<bash-stdout>a\nb</bash-stdout><bash-stderr></bash-stderr>"),
            line("u3", "u2", ShellBlocks.prompt("look at this", after: [ShellRun(command: "pwd", stdout: "/x")])),
        ]
        let url = FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID()).jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        var b = TranscriptOutlineBuilder(includeUnsupported: false, splitErrors: false)
        try TranscriptFileReader(fileURL: url).extendOutline(&b)
        #expect(b.rows.count == 2)
        guard case .shell(let offsets) = b.rows.first else { Issue.record("expected a shell row"); return }
        #expect(offsets.count == 2)
        guard case .prompt = b.rows.last else { Issue.record("a prompt with shell blocks stays a prompt"); return }
        let allPromptLike = b.rows.allSatisfy { $0.isPromptLike }; #expect(allPromptLike)
    }
}

struct SlashCommandTextTests {
    @Test func commandTagsReadAsTheTypedCommand() {
        #expect(PromptText.clean("<command-name>/effort</command-name>\n            <command-message>effort</command-message>\n            <command-args>xhigh</command-args>") == "/effort xhigh")
        #expect(PromptText.clean("<command-name>/clear</command-name>\n<command-message>clear</command-message>\n<command-args></command-args>") == "/clear")
        #expect(PromptText.clean("<command-message>review-feedback</command-message>\n<command-name>/review-feedback</command-name>\n<command-args>https://x/pull/1</command-args>") == "/review-feedback https://x/pull/1")
        #expect(PromptText.clean("plain <b>text</b>") == "plain <b>text</b>")
    }

    @Test func localOutputIsNotAPrompt() {
        #expect(SlashCommandText.output("<local-command-stdout>Set effort level to xhigh</local-command-stdout>") == "Set effort level to xhigh")
        #expect(SlashCommandText.output("<local-command-stdout></local-command-stdout>") == "")
        #expect(SlashCommandText.output("<local-command-stderr>Error: nope</local-command-stderr>") == "Error: nope")
        #expect(SlashCommandText.output("hello <local-command-stdout>x</local-command-stdout>") == nil)
    }
}

struct PullRequestRefTests {
    @Test func githubAndGitLabLinksAreRefs() {
        let gh = PullRequests.ref("https://github.com/asi/ngx-esp/pull/26465/files")
        #expect(gh == PullRequestRef(repository: "asi/ngx-esp", number: 26465, url: "https://github.com/asi/ngx-esp/pull/26465"))
        #expect(gh?.reference == "asi/ngx-esp#26465")
        let gl = PullRequests.ref("https://gitlab.com/group/sub/repo/-/merge_requests/12")
        #expect(gl?.repository == "group/sub/repo")
        #expect(gl?.number == 12)
        #expect(PullRequests.ref("https://github.com/asi/ngx-esp/issues/3") == nil)
        #expect(PullRequests.ref("libs/app-routes.ts") == nil)
    }

    @Test func prLinkLinesListTheSessionsPullRequests() throws {
        let lines = [
            #"{"type":"pr-link","sessionId":"s","prNumber":26185,"prUrl":"https://github.com/asi/ngx-esp/pull/26185","prRepository":"asi/ngx-esp","timestamp":"2026-11-26T15:50:20.866Z"}"#,
            #"{"type":"pr-link","sessionId":"s","prNumber":26185,"prUrl":"https://github.com/asi/ngx-esp/pull/26185","prRepository":"asi/ngx-esp","timestamp":"2026-11-26T15:50:21.105Z"}"#,
        ]
        let file = FileManager.default.temporaryDirectory.appending(path: "pr-\(UUID().uuidString).jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var b = TranscriptOutlineBuilder()
        try TranscriptFileReader(fileURL: file).extendOutline(&b)
        #expect(b.pullRequests == [PullRequestRef(repository: "asi/ngx-esp", number: 26185, url: "https://github.com/asi/ngx-esp/pull/26185")])
    }
}
