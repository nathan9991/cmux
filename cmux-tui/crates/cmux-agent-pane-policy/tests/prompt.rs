//! A permission prompt as the app shows and answers it (src/prompt.rs): the cases the macOS host's
//! Swift copy (CmuxNextAgentPane `AcpmuxPermissionPrompt`, `FeedSecretScrubber`) answered, pinned
//! before the host reads these ops instead.

use cmux_agent_pane_policy::ffi::{ERR_INVALID, ERR_UNKNOWN_OP, call};
use cmux_agent_pane_policy::prompt::{
    REDACTED, SCRUB_WINDOW, always_option, compact_json, cut, input_summary, is_question,
    is_tool_permission, once_option, option, question, scrub, scrub_prefix, shell_quoted,
    shown_command, summary, visible,
};
use serde_json::{Map, Value, json};

fn object(value: Value) -> Map<String, Value> {
    match value {
        Value::Object(object) => object,
        other => panic!("not an object: {other}"),
    }
}

#[test]
fn every_secret_shape_is_redacted() {
    for secret in [
        "eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.SflKxwRJSMeKKF2QT4",
        "sk-abcdefghijklmnopqrstu",
        "ghp_abcdefghijklmnopqrstuvwxyz",
        "github_pat_abcdefghijklmnopqrstuvwxyz",
        "glpat-abcdefghijklmnopqr",
        "xoxb-1234567890-abc",
        "AKIAABCDEFGHIJKLMNOP",
        "AIzaabcdefghijklmnopqrstuvwxyz0123456",
        "npm_abcdefghijklmnopqrstuvwxyz0123456789",
    ] {
        assert_eq!(scrub(&format!("use {secret} now")), format!("use {REDACTED} now"), "{secret}");
    }
    assert_eq!(
        scrub("git clone https://me:hunter2@example.com/x"),
        format!("git clone {REDACTED}example.com/x")
    );
}

#[test]
fn a_named_value_keeps_its_name() {
    assert_eq!(scrub("X-Up: Bearer abcdef123"), format!("X-Up: Bearer {REDACTED}"));
    // The bearer value goes first; then `Authorization:`'s own value, the word "Bearer".
    assert_eq!(
        scrub("Authorization: Bearer abcdef123"),
        format!("Authorization: {REDACTED} {REDACTED}")
    );
    assert_eq!(scrub("api_key=abcd1234 next"), format!("api_key={REDACTED} next"));
    assert_eq!(scrub(r#"{"password": "s3cret!"}"#), format!(r#"{{"password": "{REDACTED}"}}"#));
    // Too short to be a secret.
    assert_eq!(scrub("token=abc"), "token=abc");
    assert_eq!(scrub(""), "");
    assert_eq!(scrub("nothing secret here"), "nothing secret here");
}

#[test]
fn a_private_key_is_redacted_to_its_end_or_the_texts() {
    let pem = "-----BEGIN RSA PRIVATE KEY-----\nMIIE\nabc\n-----END RSA PRIVATE KEY-----";
    assert_eq!(scrub(&format!("key:\n{pem}\nafter")), format!("key:\n{REDACTED}\nafter"));
    // Cut at the window's edge: still redacted, to the end of the text.
    assert_eq!(scrub("a -----BEGIN PRIVATE KEY-----\nMIIE"), format!("a {REDACTED}"));
    // Foundation's `$` stops before one final line terminator, which stays.
    assert_eq!(scrub("a -----BEGIN PRIVATE KEY-----\nMIIE\n"), format!("a {REDACTED}\n"));
}

#[test]
fn the_prefix_scrub_reads_only_the_window() {
    let long = "x".repeat(SCRUB_WINDOW + 10);
    assert_eq!(scrub_prefix(&long).len(), SCRUB_WINDOW);
    // Characters, not bytes: an é with a combining accent is one.
    let accents = "e\u{301}".repeat(SCRUB_WINDOW + 1);
    assert_eq!(scrub_prefix(&accents).chars().count(), SCRUB_WINDOW * 2);
}

#[test]
fn invisible_characters_are_shown() {
    assert_eq!(visible("rm\u{202E}fdp.txt"), "rm<U+202E>fdp.txt");
    assert_eq!(visible("a\u{200B}b\u{FEFF}c\u{061C}"), "a<U+200B>b<U+FEFF>c<U+061C>");
    assert_eq!(visible("plain é 😀"), "plain é 😀");
}

#[test]
fn cut_counts_characters_and_ends_in_an_ellipsis() {
    assert_eq!(cut("abcdef", 4), "abc…");
    assert_eq!(cut("abcd", 4), "abcd");
    assert_eq!(cut("👨‍👩‍👧‍👦👨‍👩‍👧‍👦x", 2), "👨‍👩‍👧‍👦…");
}

#[test]
fn a_command_reads_as_a_shell_would() {
    assert_eq!(shown_command(Some(&json!("ls -la"))).as_deref(), Some("ls -la"));
    assert_eq!(
        shown_command(Some(&json!(["bash", "-lc", "rm -rf ~"]))).as_deref(),
        Some("bash -lc 'rm -rf ~'")
    );
    assert_eq!(
        shown_command(Some(&json!(["echo", "it's", ""]))).as_deref(),
        Some(r"echo 'it'\''s' ''")
    );
    assert_eq!(shown_command(Some(&json!(["a", 1]))).as_deref(), Some(r#"["a",1]"#));
    assert_eq!(
        shown_command(Some(&json!({"b": 1, "a": "x/y"}))).as_deref(),
        Some(r#"{"a":"x/y","b":1}"#)
    );
    assert_eq!(shown_command(Some(&json!(null))).as_deref(), Some("null"));
    assert_eq!(shown_command(None), None);
    assert_eq!(shell_quoted("a-b_c./=:,+@%9"), "a-b_c./=:,+@%9");
    assert_eq!(shell_quoted("é"), "'é'");
    assert_eq!(compact_json(&json!([1.0, 1.5, true])), "[1,1.5,true]");
}

#[test]
fn the_input_summary_puts_cwd_first_and_hides_env() {
    let (fields, truncated) =
        input_summary(&object(json!({"command": "ls", "path": "/tmp", "cwd": "/w", "n": 3})))
            .unwrap();
    assert_eq!(fields.get("cwd").map(String::as_str), Some("/w"));
    assert_eq!(fields.get("n").map(String::as_str), Some("3"));
    assert_eq!(fields.len(), 3);
    assert!(!truncated);
    let (fields, truncated) =
        input_summary(&object(json!({"ENV": {"A": "1"}, "path": "/p"}))).unwrap();
    assert!(truncated && !fields.contains_key("ENV"));
    // An empty env hides nothing.
    assert_eq!(input_summary(&object(json!({"env": {}}))), None);
    assert_eq!(input_summary(&object(json!({"command": "ls"}))), None);
}

#[test]
fn the_input_summary_marks_what_it_cuts() {
    // Beyond 8 fields.
    let many: Map<String, Value> = (0..9).map(|i| (format!("k{i}"), json!(i))).collect();
    let (fields, truncated) = input_summary(&many).unwrap();
    assert!(truncated && fields.len() == 8 && !fields.contains_key("k8"));
    // A long value, a long name, a redaction.
    let (fields, truncated) = input_summary(&object(json!({"v": "x".repeat(201)}))).unwrap();
    assert!(truncated && fields["v"].chars().count() == 200 && fields["v"].ends_with('…'));
    assert!(input_summary(&object(json!({"k".repeat(41): "v"}))).unwrap().1);
    let (fields, truncated) = input_summary(&object(json!({"url": "token=abcdef123"}))).unwrap();
    assert!(truncated && fields["url"] == format!("token={REDACTED}"));
    // Two names that read the same after the cut.
    let a = format!("{}a", "k".repeat(40));
    let b = format!("{}b", "k".repeat(40));
    let (fields, truncated) = input_summary(&object(json!({a: "1", b: "2"}))).unwrap();
    assert!(truncated && fields.len() == 1);
}

#[test]
fn options_map_only_when_offered_once() {
    let offered = [
        json!({"kind": "allow_once", "optionId": "a1"}),
        json!({"kind": "allow_always", "optionId": "aa"}),
        json!({"kind": "reject_always", "optionId": "ra"}),
    ];
    assert_eq!(option(true, &offered), Some("a1"));
    assert_eq!(option(false, &offered), Some("ra"));
    assert_eq!(once_option(false, &offered), None);
    assert_eq!(once_option(true, &offered), Some("a1"));
    assert_eq!(always_option(&offered), Some("aa"));
    let twice = [
        json!({"kind": "allow_once", "optionId": "a"}),
        json!({"kind": "allow_once", "optionId": "b"}),
    ];
    assert_eq!(option(true, &twice), None);
    let both = [
        json!({"kind": "reject_once", "optionId": "r1"}),
        json!({"kind": "reject_always", "optionId": "r2"}),
    ];
    assert_eq!(option(false, &both), Some("r1"));
}

#[test]
fn a_question_is_never_a_tool_permission() {
    let offered =
        json!([{"kind": "allow_once", "optionId": "a"}, {"kind": "reject_once", "optionId": "r"}]);
    let tool = object(json!({"toolCall": {"title": "Run"}, "options": offered}));
    assert!(!is_question(&tool) && is_tool_permission(&tool));
    let asked = object(
        json!({"toolCall": {"_meta": {"acpmux": {"question": {"items": []}}}}, "options": offered}),
    );
    assert!(is_question(&asked) && !is_tool_permission(&asked));
    assert_eq!(question(&asked).map(|q| Value::Object(q.clone())), Some(json!({"items": []})));
    let claude = object(json!({"toolCall": {"_meta": {"claude": {"tool": "AskUserQuestion"}}}}));
    assert!(is_question(&claude) && question(&claude).is_none());
    // A question key that is not an object still makes it a question, with no question to read.
    let odd = object(json!({"toolCall": {"_meta": {"acpmux": {"question": null}}}}));
    assert!(is_question(&odd) && question(&odd).is_none());
    assert!(!is_tool_permission(&object(
        json!({"options": [{"kind": "allow_once", "optionId": "a"}]})
    )));
}

#[test]
fn the_summary_is_the_title_then_the_command() {
    let request = |call: Value| object(json!({"toolCall": call}));
    assert_eq!(
        summary(&request(
            json!({"title": " Run tests ", "rawInput": {"command": ["cargo", "test"]}})
        )),
        "Run tests\ncargo test"
    );
    assert_eq!(summary(&request(json!({"title": "ls", "rawInput": {"command": "ls"}}))), "ls");
    assert_eq!(
        summary(&request(json!({"rawInput": {"command": "curl -H 'X-Up: Bearer abcdef123'"}}))),
        format!("curl -H 'X-Up: Bearer {REDACTED}'")
    );
    assert_eq!(summary(&request(json!({"title": "x".repeat(400)}))).chars().count(), 300);
    assert_eq!(summary(&object(json!({}))), "");
}

#[test]
fn the_prompt_ops_answer_as_the_functions_do() {
    assert_eq!(
        call("prompt_scrub", &json!({"text": "token=abcdef123"})),
        Ok(json!({"text": format!("token={REDACTED}")}))
    );
    assert_eq!(
        call("prompt_visible", &json!({"text": "a\u{200B}"})),
        Ok(json!({"text": "a<U+200B>"}))
    );
    assert_eq!(
        call("prompt_cut", &json!({"text": "abcdef", "limit": 4})),
        Ok(json!({"text": "abc…"}))
    );
    assert_eq!(
        call("prompt_shown_command", &json!({"value": ["a", "b c"]})),
        Ok(json!({"command": "a 'b c'"}))
    );
    assert_eq!(call("prompt_shown_command", &json!({})), Ok(json!({"command": null})));
    assert_eq!(
        call("prompt_input_summary", &json!({"input": {"cwd": "/w"}})),
        Ok(json!({"summary": {"fields": {"cwd": "/w"}, "truncated": false}}))
    );
    assert_eq!(call("prompt_input_summary", &json!({"input": {}})), Ok(json!({"summary": null})));
    let offered =
        json!([{"kind": "allow_once", "optionId": "a"}, {"kind": "reject_once", "optionId": "r"}]);
    assert_eq!(
        call("prompt_option", &json!({"allow": false, "offered": offered})),
        Ok(json!({"option": "r"}))
    );
    assert_eq!(
        call("prompt_once_option", &json!({"allow": true, "offered": offered})),
        Ok(json!({"option": "a"}))
    );
    assert_eq!(
        call("prompt_always_option", &json!({"offered": offered})),
        Ok(json!({"option": null}))
    );
    assert_eq!(
        call(
            "prompt_read",
            &json!({"request": {"toolCall": {"title": "Run"}, "options": offered}})
        ),
        Ok(
            json!({"is_question": false, "is_tool_permission": true, "question": null, "summary": "Run"})
        )
    );
    assert_eq!(call("prompt_cut", &json!({"text": "a"})), Err(ERR_INVALID));
    assert_eq!(call("prompt_read", &json!({"request": []})), Err(ERR_INVALID));
    assert_eq!(call("prompt_nope", &json!({})), Err(ERR_UNKNOWN_OP));
}
