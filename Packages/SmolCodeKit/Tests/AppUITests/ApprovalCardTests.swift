import AppCore
import Testing
@testable import AppUI
@testable import Runners

@MainActor
struct ApprovalCardTests {
    private func shown(_ input: JSONValue, access: [String] = []) -> ApprovalCardView.ShownInput {
        var request = ToolPermissionRequest(requestID: "r", toolName: "t", input: input, description: nil)
        request.access = access
        return ApprovalCardView.shownInput(of: request)
    }

    /// The access shows above the input, and must not take its place: both are what the user allows.
    @Test func whatIsAllowedShowsBesideTheAccess() {
        for access in [[], ["Write to /r"]] {
            #expect(shown(["file_path": "/r/a", "content": "x"], access: access) == .file("/r/a"))
            #expect(shown(["command": "ls"], access: access) == .command("ls"))
            #expect(shown(["files": [["file_path": "/r/a"]]], access: access) == .fields)
        }
    }

    @Test func aRequestForAccessAloneSaysItOnce() {
        #expect(shown(["network": ["enabled": true]], access: ["Use the network"]) == .nothing)
        #expect(shown(["network": ["enabled": true]]) == .fields)
        #expect(shown([:]) == .nothing && shown(.null) == .nothing)
    }
}
