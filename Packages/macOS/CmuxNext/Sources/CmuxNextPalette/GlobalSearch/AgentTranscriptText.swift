package import Foundation

/// The conversation text of a Claude Code or Codex session that runs in a
/// terminal on this Mac, read from the agent's transcript file. A TUI agent
/// redraws its screen, so its terminal history holds little of what was
/// said; the transcript holds all of it (the old app searched it too).
package nonisolated struct AgentTranscriptText {
    package nonisolated init() {}
    /// A terminal agent's session, as its hook reported it.
    package nonisolated struct Session: Sendable {
        /// `claude` or `codex` (`TerminalChatRoute.harness(of:)`).
        package let harness: String
        package let sessionID: String
        package let cwd: String?

        package init(harness: String, sessionID: String, cwd: String?) {
            self.harness = harness
            self.sessionID = sessionID
            self.cwd = cwd
        }
    }

    /// The session's prompts and replies, one text line per entry, oldest
    /// first; nil when its transcript is not found or not readable. The
    /// finding, reading and parsing run in Rust (cmux-palette-ranker
    /// src/transcript.rs, `transcriptLines` through `PaletteNavCore`): a
    /// Claude Code transcript under `$CLAUDE_CONFIG_DIR` or `~/.claude`, a
    /// Codex rollout under `$CODEX_HOME` or `~/.codex`; the newest 4 MiB,
    /// at most 20,000 lines. Off the main actor: it reads a file.
    @concurrent package static func lines(of session: Session, environment: [String: String] = ProcessInfo.processInfo.environment) async -> [String]? {
        func optional(_ value: String?) -> Any { value.map { $0 as Any } ?? NSNull() }
        let request: [String: Any] = [
            "op": "transcriptLines", "harness": session.harness, "sessionID": session.sessionID, "cwd": optional(session.cwd),
            "home": FileManager.default.homeDirectoryForCurrentUser.path, "codexHome": optional(environment["CODEX_HOME"]),
            "claudeConfigDir": optional(environment["CLAUDE_CONFIG_DIR"]),
        ]
        return (PaletteNavCore.answer(request) as? [String: Any])?["lines"] as? [String]
    }
}
