import Testing
@testable import ReadModel

/// A step's description in the running and finished forms, like the desktop app (ADR 0106).
struct ActivityPhraseTests {
    private func running(_ s: String) -> String? { ActivityPhrase.forms(s)?.running }
    private func done(_ s: String) -> String? { ActivityPhrase.forms(s)?.done }

    @Test func theDesktopsExamples() {
        #expect(running("Switch to master and pull latest from origin") == "Switching to master and pulling latest from origin")
        #expect(running("Stage app and wiring files and commit") == "Staging app and wiring files and committing")
        #expect(done("Switch to master and pull latest from origin") == "Switched to master and pulled latest from origin")
    }

    @Test func verbForms() {
        #expect(ActivityPhrase.ing("stop") == "stopping" && ActivityPhrase.past("stop") == "stopped")
        #expect(ActivityPhrase.ing("run") == "running" && ActivityPhrase.past("run") == "ran")
        #expect(ActivityPhrase.ing("commit") == "committing" && ActivityPhrase.past("commit") == "committed")
        #expect(ActivityPhrase.ing("copy") == "copying" && ActivityPhrase.past("copy") == "copied")
        #expect(ActivityPhrase.ing("create") == "creating" && ActivityPhrase.past("create") == "created")
        #expect(ActivityPhrase.ing("see") == "seeing" && ActivityPhrase.ing("try") == "trying")
        #expect(ActivityPhrase.ing("fix") == "fixing" && ActivityPhrase.past("fix") == "fixed")
    }

    @Test func prefixedVerbs() {
        #expect(running("Re-run failing tests") == "Re-running failing tests")
        #expect(done("re-run failing tests") == "re-ran failing tests")
    }

    @Test func otherDescriptionsStayAsWritten() {
        #expect(running("Validate content") == "Validating content")
        #expect(running("Git status") == nil)                 // not a verb
        #expect(running("List of open PRs") == nil)           // "of" after it: a noun
        #expect(running("API check") == nil)                  // all caps
        #expect(running("") == nil)
    }

    @Test func followingVerbsOnlyWhenTheyAreTheDescriptions() {
        #expect(running("Build and test the app") == "Building and testing the app")
        // "check" has a verb of its own right after: it isn't joined.
        #expect(running("Build and check passes") == "Building and check passes")
        // Ambiguous words stay.
        #expect(running("Run tests and output") == "Running tests and output")
        #expect(running("Install deps then lint") == "Installing deps then linting")
    }
}
