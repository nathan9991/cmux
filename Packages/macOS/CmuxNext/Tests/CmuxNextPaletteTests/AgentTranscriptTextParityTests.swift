@testable import CmuxNextPalette
import Foundation
import Testing

/// Agent transcript reading moved from Swift to Rust (cmux-palette-ranker src/transcript.rs).
/// These pin the deleted Swift reader through the bridge: where a transcript is found and which
/// lines global search gets from it.
@Suite
struct AgentTranscriptTextParityTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aClaudeTranscriptIsFoundByItsCwdSlugAndKeepsWhatWasSaid() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("projects/-Users-me-src-api")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let lines = [
            #"{"type":"user","message":{"content":"  fix the build \n\n then ship "}}"#,
            #"{"type":"user","isMeta":true,"message":{"content":"meta"}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done."},{"type":"tool_use","text":"no"}]}}"#,
            #"{"type":"user","message":{"content":"<system-reminder>skip"}}"#,
            "not json",
        ]
        try lines.joined(separator: "\n").write(to: project.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)
        let session = AgentTranscriptText.Session(harness: "claude", sessionID: "s1", cwd: "/Users/me/src/api")
        let found = await AgentTranscriptText.lines(of: session, environment: ["CLAUDE_CONFIG_DIR": root.path])
        #expect(found == ["fix the build", "then ship", "Done."])
        let escaping = AgentTranscriptText.Session(harness: "claude", sessionID: "../s1", cwd: nil)
        #expect(await AgentTranscriptText.lines(of: escaping, environment: ["CLAUDE_CONFIG_DIR": root.path]) == nil)
    }

    @Test func aCodexRolloutIsFoundInItsDayFolder() async throws {
        let root = try Self.folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let day = root.appendingPathComponent("sessions/2026/11/25")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        let line = #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>x"},{"type":"input_text","text":"add a test"}]}}"#
        try line.write(to: day.appendingPathComponent("rollout-2026-11-25T10-00-00-ABC.jsonl"), atomically: true, encoding: .utf8)
        let session = AgentTranscriptText.Session(harness: "codex", sessionID: "abc", cwd: nil)
        #expect(await AgentTranscriptText.lines(of: session, environment: ["CODEX_HOME": root.path]) == ["add a test"])
        let missing = AgentTranscriptText.Session(harness: "codex", sessionID: "nope", cwd: nil)
        #expect(await AgentTranscriptText.lines(of: missing, environment: ["CODEX_HOME": root.path]) == nil)
    }
}
