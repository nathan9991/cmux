//! The conversation text of a Claude Code or Codex session that runs in a terminal on this Mac,
//! read from the agent's transcript file, for global search. A TUI agent redraws its screen, so
//! its terminal history holds little of what was said; the transcript holds all of it. A port of
//! the macOS palette's `AgentTranscriptText`.

use crate::nav::graph::trim_whitespace;
use serde::Deserialize;
use serde_json::{Map, Value};
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

/// The newest bytes of a transcript read: one bounded read however long the session ran.
pub const READ_BYTES: u64 = 4 * 1024 * 1024;
/// Longer lines are tool payloads (images, file dumps), skipped unparsed.
pub const MAX_LINE_BYTES: usize = 256 * 1024;
/// Lines kept per session, newest kept.
pub const MAX_LINES: usize = 20_000;
/// Codex day folders looked through for a session's rollout, newest first.
pub const CODEX_DAYS: usize = 120;

/// Entries the harness writes itself, not what was said (a prompt of pasted HTML still counts).
pub const CLAUDE_WRAPPERS: [&str; 7] = [
    "<command-",
    "<local-command-",
    "<system-reminder>",
    "<user-prompt-submit-hook>",
    "<bash-",
    "<task-notification>",
    "<command-message>",
];
pub const CODEX_WRAPPERS: [&str; 5] = [
    "<environment_context>",
    "<user_instructions>",
    "<permissions",
    "<turn_aborted>",
    "# AGENTS.md",
];

/// A terminal agent's session as its hook reported it, and where its harness keeps transcripts.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Session {
    /// `claude` or `codex`.
    pub harness: String,
    #[serde(rename = "sessionID")]
    pub session_id: String,
    pub cwd: Option<String>,
    /// The user's home folder.
    pub home: String,
    /// `$CODEX_HOME`, when set.
    pub codex_home: Option<String>,
    /// `$CLAUDE_CONFIG_DIR`, when set.
    pub claude_config_dir: Option<String>,
}

/// The session's prompts and replies, one text line per entry, oldest first; `None` when its
/// transcript is not found or not readable.
pub fn lines(session: &Session) -> Option<Vec<String>> {
    let path = transcript(session)?;
    let data = tail(&path)?;
    Some(lines_of(&data, session.harness == "codex"))
}

/// The text lines of transcript bytes (`codex`: a Codex rollout, else a Claude Code transcript).
pub fn lines_of(data: &[u8], codex: bool) -> Vec<String> {
    let mut lines = Vec::new();
    for line in data.split(|&byte| byte == b'\n').filter(|line| !line.is_empty()) {
        if line.len() > MAX_LINE_BYTES {
            continue;
        }
        let Ok(Value::Object(object)) = serde_json::from_slice::<Value>(line) else { continue };
        let texts = if codex { codex_texts(&object) } else { claude_texts(&object) };
        for text in texts {
            for row in text.split(is_newline) {
                let trimmed = trim_whitespace(row);
                if !trimmed.is_empty() {
                    lines.push(trimmed.to_owned());
                }
            }
        }
    }
    if lines.len() > MAX_LINES {
        lines.drain(..lines.len() - MAX_LINES);
    }
    lines
}

/// Swift's `Character.isNewline`.
fn is_newline(c: char) -> bool {
    matches!(c, '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}')
}

/// The transcript file: `$CLAUDE_CONFIG_DIR` or `~/.claude` `/projects/<cwd slug>/<id>.jsonl`
/// (any project folder when the slug misses), or `$CODEX_HOME` or `~/.codex`
/// `/sessions/<y>/<m>/<d>/rollout-…-<id>.jsonl`.
pub fn transcript(session: &Session) -> Option<PathBuf> {
    let id = &session.session_id;
    // A session id names a file: refuse one that could leave its folder.
    if id.is_empty() || id.contains('/') || id.starts_with('.') {
        return None;
    }
    let home = Path::new(&session.home);
    if session.harness == "codex" {
        let root = session
            .codex_home
            .as_ref()
            .map_or_else(|| home.join(".codex"), PathBuf::from)
            .join("sessions");
        let suffix = format!("-{}.jsonl", id.to_lowercase());
        let mut days = 0;
        for year in children(&root) {
            for month in children(&year) {
                for day in children(&month) {
                    if let Ok(entries) = fs::read_dir(&day) {
                        for entry in entries.flatten() {
                            let name = entry.file_name().to_string_lossy().into_owned();
                            if name.to_lowercase().ends_with(&suffix) {
                                return Some(day.join(name));
                            }
                        }
                    }
                    days += 1;
                    if days >= CODEX_DAYS {
                        return None;
                    }
                }
            }
        }
        return None;
    }
    let projects = session
        .claude_config_dir
        .as_ref()
        .map_or_else(|| home.join(".claude"), PathBuf::from)
        .join("projects");
    let file = format!("{id}.jsonl");
    if let Some(cwd) = &session.cwd {
        let slug: String =
            cwd.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
        let candidate = projects.join(slug).join(&file);
        if candidate.exists() {
            return Some(candidate);
        }
    }
    children(&projects)
        .into_iter()
        .map(|project| project.join(&file))
        .find(|candidate| candidate.exists())
}

/// Entries of a folder, newest name first (Codex folders are dates), without dot entries.
fn children(path: &Path) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(path) else { return Vec::new() };
    let mut names: Vec<String> = entries
        .flatten()
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .filter(|name| !name.starts_with('.'))
        .collect();
    names.sort_by(|a, b| b.cmp(a));
    names.into_iter().map(|name| path.join(name)).collect()
}

/// The last [`READ_BYTES`] of the file, from its first whole line.
fn tail(path: &Path) -> Option<Vec<u8>> {
    let mut file = fs::File::open(path).ok()?;
    let size = file.seek(SeekFrom::End(0)).ok()?;
    let start = size.saturating_sub(READ_BYTES);
    file.seek(SeekFrom::Start(start)).ok()?;
    let mut data = Vec::new();
    file.read_to_end(&mut data).ok()?;
    if start > 0
        && let Some(newline) = data.iter().position(|&byte| byte == b'\n')
    {
        data.drain(..=newline);
    }
    Some(data)
}

/// A Claude Code line's user or assistant text; the harness's own wrapped entries are skipped.
pub fn claude_texts(object: &Map<String, Value>) -> Vec<String> {
    let Some(kind) = object.get("type").and_then(Value::as_str) else { return Vec::new() };
    if (kind != "user" && kind != "assistant")
        || object.get("isMeta").and_then(Value::as_bool) == Some(true)
    {
        return Vec::new();
    }
    let Some(Value::Object(message)) = object.get("message") else { return Vec::new() };
    let texts: Vec<&str> = match message.get("content") {
        Some(Value::String(text)) => vec![text.as_str()],
        Some(Value::Array(blocks)) if blocks.iter().all(Value::is_object) => blocks
            .iter()
            .filter(|block| block.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|block| block.get("text").and_then(Value::as_str))
            .collect(),
        _ => Vec::new(),
    };
    texts
        .into_iter()
        .filter(|text| !CLAUDE_WRAPPERS.iter().any(|wrapper| text.starts_with(wrapper)))
        .map(str::to_owned)
        .collect()
}

/// A Codex rollout line's user or assistant message text; injected context entries are skipped.
pub fn codex_texts(object: &Map<String, Value>) -> Vec<String> {
    if object.get("type").and_then(Value::as_str) != Some("response_item") {
        return Vec::new();
    }
    let Some(Value::Object(payload)) = object.get("payload") else { return Vec::new() };
    if payload.get("type").and_then(Value::as_str) != Some("message") {
        return Vec::new();
    }
    let role = payload.get("role").and_then(Value::as_str);
    if role != Some("user") && role != Some("assistant") {
        return Vec::new();
    }
    let Some(Value::Array(blocks)) = payload.get("content") else { return Vec::new() };
    if !blocks.iter().all(Value::is_object) {
        return Vec::new();
    }
    blocks
        .iter()
        .filter(|block| {
            matches!(block.get("type").and_then(Value::as_str), Some("input_text" | "output_text"))
        })
        .filter_map(|block| block.get("text").and_then(Value::as_str))
        .filter(|text| !CODEX_WRAPPERS.iter().any(|wrapper| text.starts_with(wrapper)))
        .map(str::to_owned)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn object(value: Value) -> Map<String, Value> {
        match value {
            Value::Object(map) => map,
            _ => unreachable!(),
        }
    }

    #[test]
    fn claude_lines_keep_what_was_said() {
        assert_eq!(
            claude_texts(&object(json!({"type": "user", "message": {"content": "fix the build"}}))),
            ["fix the build"]
        );
        assert_eq!(
            claude_texts(&object(json!({"type": "assistant", "message": {"content": [
                {"type": "text", "text": "Done."}, {"type": "tool_use", "text": "x"}, {"type": "text", "text": "<system-reminder>no"}
            ]}}))),
            ["Done."]
        );
        assert!(
            claude_texts(&object(
                json!({"type": "user", "isMeta": true, "message": {"content": "x"}})
            ))
            .is_empty()
        );
        assert!(
            claude_texts(&object(json!({"type": "summary", "message": {"content": "x"}})))
                .is_empty()
        );
        assert!(
            claude_texts(&object(json!({"type": "user", "message": {"content": [1, 2]}})))
                .is_empty()
        );
    }

    #[test]
    fn codex_lines_keep_messages_without_injected_context() {
        let line = json!({"type": "response_item", "payload": {"type": "message", "role": "user", "content": [
            {"type": "input_text", "text": "<environment_context>cwd"},
            {"type": "input_text", "text": "add a test"},
            {"type": "output_text", "text": "ok"},
            {"type": "image", "text": "no"}
        ]}});
        assert_eq!(codex_texts(&object(line)), ["add a test", "ok"]);
        let developer = json!({"type": "response_item", "payload": {"type": "message", "role": "developer",
            "content": [{"type": "input_text", "text": "x"}]}});
        assert!(codex_texts(&object(developer)).is_empty());
    }

    #[test]
    fn lines_split_trim_skip_long_lines_and_keep_the_newest() {
        let mut data = Vec::new();
        data.extend_from_slice(
            b"{\"type\":\"user\",\"message\":{\"content\":\"  one \\r\\n\\n two\\u2028three \"}}",
        );
        data.extend_from_slice(b"\nnot json\n\n");
        let long = format!(
            r#"{{"type":"user","message":{{"content":"{}"}}}}"#,
            "x".repeat(MAX_LINE_BYTES)
        );
        data.extend_from_slice(long.as_bytes());
        data.push(b'\n');
        assert_eq!(lines_of(&data, false), ["one", "two", "three"]);
        let many: Vec<u8> = (0..MAX_LINES + 3)
            .flat_map(|i| {
                format!("{{\"type\":\"user\",\"message\":{{\"content\":\"{i}\"}}}}\n").into_bytes()
            })
            .collect();
        let kept = lines_of(&many, false);
        assert_eq!(kept.len(), MAX_LINES);
        assert_eq!(kept[0], "3");
    }

    #[test]
    fn transcripts_are_found_by_slug_any_project_or_codex_day() {
        let root = std::env::temp_dir().join(format!("cmux-transcript-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let projects = root.join(".claude/projects");
        fs::create_dir_all(projects.join("-Users-me-src-api")).unwrap();
        fs::create_dir_all(projects.join("other")).unwrap();
        fs::write(projects.join("-Users-me-src-api/s1.jsonl"), "{}\n").unwrap();
        fs::write(projects.join("other/s2.jsonl"), "{}\n").unwrap();
        let session = |harness: &str, id: &str, cwd: Option<&str>| Session {
            harness: harness.into(),
            session_id: id.into(),
            cwd: cwd.map(str::to_owned),
            home: root.to_string_lossy().into_owned(),
            ..Session::default()
        };
        assert_eq!(
            transcript(&session("claude", "s1", Some("/Users/me/src/api"))),
            Some(projects.join("-Users-me-src-api/s1.jsonl"))
        );
        assert_eq!(
            transcript(&session("claude", "s2", Some("/x"))),
            Some(projects.join("other/s2.jsonl"))
        );
        assert_eq!(transcript(&session("claude", "../s1", None)), None);
        assert_eq!(transcript(&session("claude", ".s1", None)), None);
        let day = root.join(".codex/sessions/2026/11/25");
        fs::create_dir_all(&day).unwrap();
        fs::create_dir_all(root.join(".codex/sessions/2026/11/24")).unwrap();
        fs::write(day.join("rollout-2026-11-25T10-00-00-ABC.jsonl"), "{}\n").unwrap();
        assert_eq!(
            transcript(&session("codex", "abc", None)),
            Some(day.join("rollout-2026-11-25T10-00-00-ABC.jsonl"))
        );
        assert_eq!(transcript(&session("codex", "missing", None)), None);
        let custom = Session {
            codex_home: Some(root.join("nowhere").to_string_lossy().into_owned()),
            ..session("codex", "abc", None)
        };
        assert_eq!(transcript(&custom), None);
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn a_long_file_is_read_from_its_first_whole_line_in_the_tail() {
        let root =
            std::env::temp_dir().join(format!("cmux-transcript-tail-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        let path = root.join("t.jsonl");
        let filler = format!("{}\n", "y".repeat(1000));
        let mut data = filler.repeat((READ_BYTES as usize / filler.len()) + 2).into_bytes();
        data.extend_from_slice(b"{\"type\":\"user\",\"message\":{\"content\":\"last\"}}\n");
        fs::write(&path, &data).unwrap();
        let tail = tail(&path).unwrap();
        assert!(tail.len() <= READ_BYTES as usize);
        assert_eq!(tail.first(), Some(&b'y'));
        assert_eq!(lines_of(&tail, false), ["last"]);
        let _ = fs::remove_dir_all(&root);
    }
}
