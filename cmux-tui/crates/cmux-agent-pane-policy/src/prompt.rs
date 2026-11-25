//! An acpmux permission prompt as the app reads it for the person (CmuxNextAgentPane
//! `AcpmuxPermissionPrompt` and `FeedSecretScrubber`, which call these through the `prompt_*` ops of
//! [`crate::ffi::call`]): the feed bridge (an answer from the phone) and the approval banners share
//! them. Allow maps to the offered `allow_once` option, deny to the offered reject option; an option
//! kind offered twice maps to nothing. Shown text is scrubbed of secret shapes and shows invisible
//! characters. Lengths count what Swift's `String.count` counts: extended grapheme clusters.

use regex::Regex;
use serde_json::{Map, Value};
use std::collections::BTreeMap;
use std::fmt::Write;
use std::sync::LazyLock;
use unicode_segmentation::UnicodeSegmentation;

/// What a secret is replaced with.
pub const REDACTED: &str = "[redacted]";

/// Characters of a text the feed hand-off scrubs: above the 4096 the post keeps, with room for
/// redactions that shorten it. 13 regex passes over unbounded program output ran on the main actor
/// (cx-9c8m); a secret cut at the edge is still redacted (the PEM pattern runs to the end of input).
pub const SCRUB_WINDOW: usize = 16 * 1024;

/// Patterns whose whole match is a secret.
static WHOLE: LazyLock<Vec<Regex>> = LazyLock::new(|| {
    [
        r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z0-9 ]*PRIVATE KEY-----|$)",
        r"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}",
        r"\b(sk|pk|rk)-[A-Za-z0-9_-]{16,}",
        r"\b(ghp|gho|ghs|ghu|ghr)_[A-Za-z0-9]{20,}",
        r"\bgithub_pat_[A-Za-z0-9_]{20,}",
        r"\bglpat-[A-Za-z0-9_-]{16,}",
        r"\bxox[abposr]-[A-Za-z0-9-]{10,}",
        r"\b(AKIA|ASIA)[0-9A-Z]{16}\b",
        r"\bAIza[0-9A-Za-z_-]{30,}",
        r"\bnpm_[A-Za-z0-9]{30,}",
        r"(?i)\b[a-z][a-z0-9+.-]*://[^\s/:@]+:[^\s/@]+@",
    ]
    .into_iter()
    .filter_map(|pattern| Regex::new(pattern).ok())
    .collect()
});

/// `Bearer value`: the value is the secret (before `name: value`, which would stop at "Bearer").
static BEARER: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r#"(?i)(\b(?:bearer|basic)\s+)([^\s"',;]{4,})"#).ok());

/// `name: value` / `name=value`: the value is the secret.
static VALUED: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r#"(?i)(\b[a-z0-9_.-]*(?:api[_-]?key|token|secret|passw(?:or)?d|pwd|credential|auth(?:orization)?)[a-z0-9_.-]*["']?\s*[:=]\s*["']?)([^\s"',;]{4,})"#,
    )
    .ok()
});

/// Known secret shapes in `text` replaced with [`REDACTED`]: a best-effort net, not a guarantee
/// (terminal notifications stay off by default because program output can hold secrets of any shape).
pub fn scrub(text: &str) -> String {
    let mut out = text.to_owned();
    for (index, pattern) in WHOLE.iter().enumerate() {
        out = if index == 0 {
            // ICU's `$` (Foundation's regex) also matches before one line terminator that ends the
            // input, and the PEM pattern stops there, so that terminator stays in the text.
            let (body, end) = split_final_terminator(&out);
            format!("{}{end}", pattern.replace_all(body, REDACTED))
        } else {
            pattern.replace_all(&out, REDACTED).into_owned()
        };
    }
    for pattern in [&*BEARER, &*VALUED].into_iter().flatten() {
        out = pattern.replace_all(&out, format!("${{1}}{REDACTED}")).into_owned();
    }
    out
}

/// `text` without the one line terminator that ends it (ICU's: `\r\n`, LF, VT, FF, CR, NEL, LS,
/// PS), and that terminator.
fn split_final_terminator(text: &str) -> (&str, &str) {
    if let Some(body) = text.strip_suffix("\r\n") {
        return (body, "\r\n");
    }
    match text.chars().next_back() {
        Some(c @ ('\n' | '\u{0B}' | '\u{0C}' | '\r' | '\u{85}' | '\u{2028}' | '\u{2029}')) => {
            text.split_at(text.len() - c.len_utf8())
        }
        _ => (text, ""),
    }
}

/// [`scrub`] of the first [`SCRUB_WINDOW`] characters of `text`.
pub fn scrub_prefix(text: &str) -> String {
    scrub(prefix(text, SCRUB_WINDOW))
}

/// The first `count` characters (grapheme clusters) of `text`.
fn prefix(text: &str, count: usize) -> &str {
    match text.grapheme_indices(true).nth(count) {
        Some((at, _)) => &text[..at],
        None => text,
    }
}

/// The number of characters (grapheme clusters) of `text`.
fn characters(text: &str) -> usize {
    text.graphemes(true).count()
}

/// At most `limit` characters, the last one an ellipsis when cut.
pub fn cut(text: &str, limit: usize) -> String {
    if characters(text) > limit {
        format!("{}…", prefix(text, limit.saturating_sub(1)))
    } else {
        text.to_owned()
    }
}

/// Bidi controls and zero-width characters shown as `<U+XXXX>`, so a command cannot read one way
/// and run another.
pub fn visible(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match u32::from(c) {
            0x061C
            | 0x180E
            | 0x200B..=0x200F
            | 0x202A..=0x202E
            | 0x2060..=0x2064
            | 0x2066..=0x2069
            | 0xFEFF => {
                let _ = write!(out, "<U+{:04X}>", u32::from(c));
            }
            _ => out.push(c),
        }
    }
    out
}

/// A word as a shell reads it: plain when it is only ASCII letters, digits and `-_./=:,+@%`, else
/// single-quoted.
pub fn shell_quoted(word: &str) -> String {
    let plain = !word.is_empty()
        && word.chars().all(|c| c.is_ascii_alphanumeric() || "-_./=:,+@%".contains(c));
    if plain { word.to_owned() } else { format!("'{}'", word.replace('\'', r"'\''")) }
}

/// Compact JSON with sorted keys and unescaped slashes, as Foundation writes it
/// (`JSONSerialization` `.sortedKeys`, `.withoutEscapingSlashes`): an integral float below 1e15 in
/// size is written as an integer.
pub fn compact_json(value: &Value) -> String {
    let mut out = String::new();
    write_compact(value, &mut out);
    out
}

fn write_compact(value: &Value, out: &mut String) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(b) => out.push_str(if *b { "true" } else { "false" }),
        Value::Number(n) => match n.as_f64() {
            Some(f) if !n.is_i64() && !n.is_u64() && f.fract() == 0.0 && f.abs() < 1e15 => {
                let _ = write!(out, "{f:.0}");
            }
            _ => {
                let _ = write!(out, "{n}");
            }
        },
        Value::String(s) => out.push_str(&serde_json::to_string(s).unwrap_or_default()),
        Value::Array(items) => {
            out.push('[');
            for (i, item) in items.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_compact(item, out);
            }
            out.push(']');
        }
        Value::Object(object) => {
            let mut keys: Vec<&String> = object.keys().collect();
            keys.sort();
            out.push('{');
            for (i, key) in keys.into_iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&serde_json::to_string(key).unwrap_or_default());
                out.push(':');
                write_compact(&object[key], out);
            }
            out.push('}');
        }
    }
}

/// The command a tool input runs: a string, or an argv array joined as a shell would read it
/// (`["bash", "-lc", "rm -rf ~"]` shows as `bash -lc 'rm -rf ~'`). An array with other values, or
/// any other value, shows as compact JSON. None when there is no value.
pub fn shown_command(value: Option<&Value>) -> Option<String> {
    let value = value?;
    if let Some(text) = value.as_str() {
        return Some(text.to_owned());
    }
    let Some(parts) = value.as_array() else { return Some(compact_json(value)) };
    let words: Option<Vec<&str>> = parts.iter().map(Value::as_str).collect();
    Some(match words {
        Some(words) => words.into_iter().map(shell_quoted).collect::<Vec<_>>().join(" "),
        None => compact_json(value),
    })
}

/// A short, scrubbed summary of a tool's input besides its command: field names with their values
/// (strings as they are, other values as compact JSON), `cwd` first whenever present. `env` is never
/// shown, and a non-empty one marks the summary truncated. `truncated`: a field beyond the first 8, a
/// long name (over 40), a long value (over 200), a redaction, two names that read the same after the
/// cut, or `env` (the phone then never allows). None when nothing is shown and nothing was cut.
pub fn input_summary(input: &Map<String, Value>) -> Option<(BTreeMap<String, String>, bool)> {
    let mut truncated = input.iter().any(|(key, value)| {
        key.to_lowercase() == "env" && !value.as_object().is_some_and(Map::is_empty)
    });
    let mut shown: Vec<(&String, &Value)> =
        input.iter().filter(|(key, _)| key.to_lowercase() != "env" && *key != "command").collect();
    shown.sort_by(|a, b| (a.0 != "cwd", a.0).cmp(&(b.0 != "cwd", b.0)));
    if shown.len() > 8 {
        truncated = true;
    }
    let mut out = BTreeMap::new();
    for (key, value) in shown.iter().take(8) {
        let raw = value.as_str().map_or_else(|| compact_json(value), str::to_owned);
        let scrubbed = scrub(&raw);
        // A redaction must never hide what the person signs.
        if scrubbed != raw {
            truncated = true;
        }
        let text = visible(&scrubbed);
        if characters(key) > 40 || characters(&text) > 200 {
            truncated = true;
        }
        out.insert(cut(&visible(key), 40), cut(&text, 200));
    }
    // Two shown names that read the same after the cut collide: one value is not shown.
    if out.len() < shown.len().min(8) {
        truncated = true;
    }
    (!out.is_empty() || truncated).then_some((out, truncated))
}

/// The id of the one offered option of `kind`; None when it is offered not exactly once.
fn single_option<'a>(offered: &'a [Value], kind: &str) -> Option<&'a str> {
    let mut matches =
        offered.iter().filter(|o| o.get("kind").and_then(Value::as_str) == Some(kind));
    let only = matches.next()?;
    if matches.next().is_some() {
        return None;
    }
    only.get("optionId").and_then(Value::as_str)
}

/// The one option of kind `allow_once` (allow) or `reject_once` (deny): never a lasting choice.
pub fn once_option(allow: bool, offered: &[Value]) -> Option<&str> {
    single_option(offered, if allow { "allow_once" } else { "reject_once" })
}

/// The one option of kind `allow_always` (a banner's Always allow).
pub fn always_option(offered: &[Value]) -> Option<&str> {
    single_option(offered, "allow_always")
}

/// The option an allow once (`allow`) or a deny maps to: `allow_once`, else for a deny
/// `reject_once` and then `reject_always`, each only when offered exactly once.
pub fn option(allow: bool, offered: &[Value]) -> Option<&str> {
    let kinds: &[&str] = if allow { &["allow_once"] } else { &["reject_once", "reject_always"] };
    kinds.iter().find_map(|kind| single_option(offered, kind))
}

fn tool_meta(request: &Map<String, Value>) -> Option<&Map<String, Value>> {
    request.get("toolCall")?.as_object()?.get("_meta")?.as_object()
}

/// The daemon's normalized question of a request, `toolCall._meta.acpmux.question`
/// (`{harness, agent, items: [{id, header?, prompt, options, …}]}`, acpmux `hub/questions.rs`),
/// when it is an object.
pub fn question(request: &Map<String, Value>) -> Option<&Map<String, Value>> {
    tool_meta(request)?.get("acpmux")?.as_object()?.get("question")?.as_object()
}

/// True when the request is a question an agent asks a person, never a tool permission: it carries
/// `toolCall._meta.acpmux.question` (any value, null too), or it is Claude Code's AskUserQuestion
/// (`_meta.claude.tool`), as acpmux's own `needs_person` reads it.
pub fn is_question(request: &Map<String, Value>) -> bool {
    let Some(meta) = tool_meta(request) else { return false };
    let acpmux_question = meta
        .get("acpmux")
        .and_then(Value::as_object)
        .and_then(|acpmux| acpmux.get("question"))
        .is_some();
    let claude_ask = meta
        .get("claude")
        .and_then(Value::as_object)
        .and_then(|claude| claude.get("tool"))
        .and_then(Value::as_str)
        == Some("AskUserQuestion");
    acpmux_question || claude_ask
}

/// A tool permission both buttons can answer: not a question, and it offers an allow once and a deny.
pub fn is_tool_permission(request: &Map<String, Value>) -> bool {
    let offered = offered(request);
    !is_question(request) && option(true, offered).is_some() && option(false, offered).is_some()
}

/// The options a request offers (`options`; each an object, or nothing).
fn offered(request: &Map<String, Value>) -> &[Value] {
    request.get("options").and_then(Value::as_array).map_or(&[], Vec::as_slice)
}

/// What the prompt asks to do, for a banner: its tool call's title, then the command it runs, each
/// scrubbed of secrets, invisible characters shown and trimmed; the command only when it differs
/// from the title; at most 300 characters.
pub fn summary(request: &Map<String, Value>) -> String {
    let call = request.get("toolCall").and_then(Value::as_object);
    let title = call.and_then(|c| c.get("title")).and_then(Value::as_str).map(str::to_owned);
    let command = call
        .and_then(|c| c.get("rawInput"))
        .and_then(Value::as_object)
        .and_then(|input| shown_command(input.get("command")));
    let lines: Vec<String> = [title, command]
        .into_iter()
        .flatten()
        .map(|line| visible(&scrub(&line)).trim().to_owned())
        .filter(|line| !line.is_empty())
        .collect();
    let lines =
        if lines.len() == 2 && lines[0] == lines[1] { vec![lines[0].clone()] } else { lines };
    cut(&lines.join("\n"), 300)
}
