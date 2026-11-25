@testable import CmuxNextCloud
import Foundation
import Testing

/// cmux#56531: a Cloud chat's Try another approach (fork runs) and its turn checkpoints are cmux-platform's
/// `/v1/workspaces/{workspace}/…` routes. The API Worker answers 404 for them, and the platform answers the
/// value itself (no `{ok, value}` envelope), so every Cloud chat's fork said "Couldn't fork this chat".
@Suite
struct CloudWorkspaceRoutesTests {
    /// A selection whose API Worker and platform are different origins, as every real backend's are.
    @Test func workspaceRoutesGoToThePlatformOriginNotTheAPIWorker() throws {
        let configuration = CloudConfiguration.resolve(bundleID: "com.cmuxterm.app.debug.walk", bundled: [:], process: [:], isDebugBuild: true)
        var selection = try #require(configuration.runtimeSelection)
        selection.platformOrigin = URL(string: "https://platform.fixture.invalid")!
        selection.apiOrigin = URL(string: "https://api.fixture.invalid")!
        let selected = configuration.selecting(selection)
        #expect(selected.workspaceAPIBaseURL() == URL(string: "https://platform.fixture.invalid"))
        #expect(selected.workspaceAPIBaseURL() != selected.ownerAPIBaseURL())
        #expect(selected.workspaceAPIBaseURL() == selected.relayAPIBaseURL())
    }

    /// The platform's own answer: the `ForkRun` itself.
    @Test func aBareForkRunIsRead() throws {
        let body = Data(#"{"id":"fork_1","workspace":"ws","sourceMachine":"vm_a","clientKey":"k","state":"ready","children":[{"id":"child_1","harness":"claude","state":"ready","machineId":"vm_child"}],"version":3,"createdAt":1,"updatedAt":2}"#.utf8)
        let reply = try CloudOwnerAPIClient.workspaceReply(status: 200, data: body, path: "/v1/workspaces/ws/fork-runs")
        struct Run: Decodable { var children: [CloudOwnerAPIClient.ForkRunChild] }
        let run = try JSONDecoder().decode(Run.self, from: reply)
        #expect(run.children == [.init(id: "child_1", harness: "claude", state: "ready", machineId: "vm_child", error: nil)])
    }

    @Test func aWorkerEnvelopeIsStillRead() throws {
        let body = Data(#"{"ok":true,"value":{"children":[]}}"#.utf8)
        let reply = try CloudOwnerAPIClient.workspaceReply(status: 200, data: body, path: "/p")
        #expect(try JSONSerialization.jsonObject(with: reply) as? [String: [String]] == ["children": []])
    }

    @Test func refusalsCarryTheirCodeInEitherShape() {
        let tagged = Data(#"{"_tag":"ForkRunBadRequest","code":"fork_run.empty_harnesses","message":"at least one harness is required"}"#.utf8)
        #expect(throws: CloudAPIError.http(status: 400, code: "fork_run.empty_harnesses", message: "at least one harness is required")) {
            try CloudOwnerAPIClient.workspaceReply(status: 400, data: tagged, path: "/p")
        }
        let wrapped = Data(#"{"ok":false,"error":{"code":"owner.unreachable","message":"down"}}"#.utf8)
        #expect(throws: CloudAPIError.http(status: 503, code: "owner.unreachable", message: "down")) {
            try CloudOwnerAPIClient.workspaceReply(status: 503, data: wrapped, path: "/p")
        }
        // The API Worker's 404 (what every Cloud chat's fork got before): an empty body.
        #expect(throws: CloudAPIError.http(status: 404, code: nil, message: nil)) {
            try CloudOwnerAPIClient.workspaceReply(status: 404, data: Data(), path: "/p")
        }
        // A 2xx body that is no JSON object is unreadable, not a refusal.
        #expect(throws: CloudAPIError.decoding("/p: not JSON")) {
            try CloudOwnerAPIClient.workspaceReply(status: 200, data: Data("[]".utf8), path: "/p")
        }
        // A 200 envelope that says it failed is a refusal too.
        #expect(throws: CloudAPIError.http(status: 200, code: "x", message: nil)) {
            try CloudOwnerAPIClient.workspaceReply(status: 200, data: Data(#"{"ok":false,"error":{"code":"x"}}"#.utf8), path: "/p")
        }
    }
}
