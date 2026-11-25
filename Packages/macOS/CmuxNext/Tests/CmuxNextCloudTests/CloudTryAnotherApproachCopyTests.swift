import CmuxNextCloud
import Foundation
import Testing

/// cmux#56531: a Cloud chat's Try another approach copies the chat's machine with the person's own CloudDO ops
/// (`cloud.snapshot.create`, then `cloud.snapshot.restore`), as `cmux vm fork` does. RED before: it asked the platform
/// for a fork run, whose source lookup reads TeamMachines; a Cloud chat's machine is a CloudDO row with no team machine
/// record, so every Cloud chat (every harness) said "Couldn't fork this chat".
@MainActor
@Suite
struct CloudTryAnotherApproachCopyTests {
    let plan = CloudTryAnotherApproach.Plan(
        workspace: "workspace-gallery", sourceMachine: "vm_parent0000000000000", session: "parent-session",
        harness: "codex", throughSeq: 4, clientKey: "try-parent-session-4", parentLabel: "Try another approach · Gallery")

    @Test func copiesTheSourceMachineBySnapshotThenRestore() async throws {
        var calls: [String] = []
        let child = try await CloudTryAnotherApproach.copyMachine(plan) { op, arg, value, answers in
            calls.append("\(op) \(arg)=\(value) -> \(answers)")
            return op == "cloud.snapshot.create" ? "snap_1" : "vm_child000000000000000"
        }
        #expect(calls == ["cloud.snapshot.create machine=vm_parent0000000000000 -> snapshot",
                          "cloud.snapshot.restore snapshot=snap_1 -> machine"])
        #expect(child.machineId == "vm_child000000000000000")
        #expect(child.harness == "codex")
        #expect(child.error == nil)
    }

    @Test func aRestoreWithNoMachineFailsTheForkWithItsReason() async throws {
        let fork = CloudTryAnotherApproach(
            prepare: { [plan] _, _ in plan },
            forkMachine: { plan in
                try await CloudTryAnotherApproach.copyMachine(plan) { op, _, _, _ in op == "cloud.snapshot.create" ? "snap_1" : nil }
            },
            forkTranscript: { _, _ in Issue.record("no transcript fork without a child machine"); return "" },
            openChild: { _, _, _ in Issue.record("no child chat without a child machine"); return "" })
        do {
            _ = try await fork.run(chat: "parent-chat", throughSeq: 4)
            Issue.record("the fork succeeded with no child machine")
        } catch {
            #expect(error.localizedDescription.contains("the restore answered no machine"))
        }
    }

    @Test func aSnapshotWithNoIDRestoresNothing() async throws {
        var ops: [String] = []
        let child = try await CloudTryAnotherApproach.copyMachine(plan) { op, _, _, _ in ops.append(op); return nil }
        #expect(ops == ["cloud.snapshot.create"])
        #expect(child.machineId == nil)
    }
}
