import Foundation
import Testing
@testable import AppCore

@Test func attentionStatesHaveDistinctLabels() {
    let labels = Set(AttentionState.allCases.map(\.label))
    #expect(labels.count == AttentionState.allCases.count)
}

@Test func markerEnvironmentKeyIsDerivedFromTheName() {
    #expect(AppIdentity.sessionMarkerEnvironmentKey == AppIdentity.name.uppercased() + "_SESSION")
}

struct ClaudeConfigFolderTests {
    let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    @Test func defaultIsTheHomeFolderWithTheVariableUnset() {
        let c = ClaudeConfigFolder(path: nil, home: home)
        #expect(c.folder.path == "/Users/me/.claude")
        #expect(c.projects.path == "/Users/me/.claude/projects")
        #expect(c.liveSessions.path == "/Users/me/.claude/sessions")
        #expect(c.claudeJSON.path == "/Users/me/.claude.json")
        #expect(c.environment.isEmpty)
    }

    @Test func otherFoldersHoldTheirOwnConfigFileAndPassThePathVerbatim() {
        let c = ClaudeConfigFolder(path: "/Users/me/.claude-work/", home: home)
        #expect(c.projects.path == "/Users/me/.claude-work/projects")
        #expect(c.claudeJSON.path == "/Users/me/.claude-work/.claude.json")
        #expect(c.environment == ["CLAUDE_CONFIG_DIR": "/Users/me/.claude-work/"])
    }

    @Test func storedPathExpandsTildeOnlyAndRefusesRelativePaths() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(ClaudeConfigFolder.storedPath("~/.claude-work") == home + "/.claude-work")
        #expect(ClaudeConfigFolder.storedPath(" /tmp/x/ ") == "/tmp/x/")
        #expect(ClaudeConfigFolder.storedPath("relative/x") == nil)
    }
}

struct CredentialEnvironmentTests {
    @Test func listsSetVariablesAndIgnoresProviderSwitchesThatAreOff() {
        #expect(CredentialEnvironment.active(in: ["PATH": "/bin"]).isEmpty)
        #expect(CredentialEnvironment.active(in: ["CLAUDE_CODE_OAUTH_TOKEN": "t", "ANTHROPIC_API_KEY": "k"])
                == ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"])
        #expect(CredentialEnvironment.active(in: ["CLAUDE_CODE_USE_BEDROCK": "0", "CLAUDE_CODE_USE_VERTEX": ""]).isEmpty)
        #expect(CredentialEnvironment.active(in: ["CLAUDE_CODE_USE_VERTEX": "1", "ANTHROPIC_AUTH_TOKEN": " "])
                == ["CLAUDE_CODE_USE_VERTEX"])
    }
}
