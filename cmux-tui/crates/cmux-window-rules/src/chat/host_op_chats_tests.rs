//! The Swift decoder's chat and agent cases, pinned (AgentPaneRequest+Decoding.swift).

use serde_json::{Value, json};

use super::*;

fn chat(method: &str, params: Value) -> Option<ChatCall> {
    decode(method, params.as_object())
}

#[test]
fn folders_and_projects() {
    assert_eq!(
        chat("workspace.useFolder", json!({ "cwd": "anything", "confirm": true })),
        Some(ChatCall::UseFolder { cwd: "anything".into(), confirm: true })
    );
    assert_eq!(
        chat("workspace.useFolder", json!({ "cwd": "/a", "confirm": "yes" })),
        Some(ChatCall::UseFolder { cwd: "/a".into(), confirm: false })
    );
    assert_eq!(chat("workspace.useFolder", json!({ "cwd": "x".repeat(8193) })), None);
    assert_eq!(chat("project.list", Value::Null), Some(ChatCall::ListProjects { query: None }));
    let Some(ChatCall::ListProjects { query: Some(query) }) =
        chat("project.list", json!({ "query": "q".repeat(600) }))
    else {
        panic!("a list");
    };
    assert_eq!(query.len(), 512);
    assert_eq!(
        chat("project.icon", json!({ "cwd": "/p" })),
        Some(ChatCall::ProjectIcon { cwd: "/p".into() })
    );
    assert_eq!(chat("project.icon", json!({ "cwd": "p" })), None);
}

#[test]
fn avatars_and_the_mini_player() {
    assert_eq!(
        chat("agent.avatar", json!({ "sessionId": "s" })),
        Some(ChatCall::AgentAvatar { session: "s".into() })
    );
    assert_eq!(
        chat("agent.avatar.set", json!({ "sessionId": "s" })),
        Some(ChatCall::SetAgentAvatar { session: "s".into() })
    );
    assert_eq!(
        chat("agent.avatar.remove", json!({ "sessionId": "s" })),
        Some(ChatCall::RemoveAgentAvatar { session: "s".into() })
    );
    assert_eq!(chat("agent.avatar", json!({ "sessionId": "" })), None);
    assert_eq!(chat("agent.avatar", json!({ "sessionId": "s".repeat(257) })), None);
    assert_eq!(chat("agent.mini", Value::Null), Some(ChatCall::MiniSubject));
    assert_eq!(chat("agent.mini.show", Value::Null), Some(ChatCall::ShowInMini { session: None }));
    assert_eq!(
        chat("agent.mini.show", json!({ "sessionId": 3 })),
        Some(ChatCall::ShowInMini { session: None })
    );
    assert_eq!(
        chat("agent.mini.show", json!({ "sessionId": "s" })),
        Some(ChatCall::ShowInMini { session: Some("s".into()) })
    );
    assert_eq!(chat("agent.mini.show", json!({ "sessionId": "" })), None);
}

#[test]
fn the_chiefs_face_takes_a_participant_id() {
    assert_eq!(
        chat("chief.face", json!({ "chief": "agent_a1-B" })),
        Some(ChatCall::ChiefFace { chief: "agent_a1-B".into() })
    );
    for bad in ["agent_", "agnt_abc", "agent_a b", &format!("agent_{}", "x".repeat(59))] {
        assert_eq!(chat("chief.face", json!({ "chief": bad })), None, "{bad}");
    }
}

#[test]
fn chat_keys_name_a_harness_and_a_chat() {
    for (method, make) in [
        ("chats.open", ChatCall::OpenChat { key: "claude:1".into() }),
        ("chats.openInTerminal", ChatCall::OpenChatInTerminal { key: "claude:1".into() }),
        ("chats.watch", ChatCall::WatchChat { key: "claude:1".into() }),
    ] {
        assert_eq!(chat(method, json!({ "key": "claude:1" })), Some(make), "{method}");
        assert_eq!(chat(method, json!({ "key": "nocolon" })), None, "{method}");
        assert_eq!(
            chat(method, json!({ "key": format!(":{}", "k".repeat(512)) })),
            None,
            "{method}"
        );
    }
    assert_eq!(
        chat("chats.resume", json!({ "ref": "abc" })),
        Some(ChatCall::ResumeChat { reference: "abc".into() })
    );
    assert_eq!(chat("chats.resume", json!({ "ref": " \t" })), None);
}

#[test]
fn actions_moves_and_settings_pages() {
    assert_eq!(
        chat("app.action", json!({ "id": "a" })),
        Some(ChatCall::AppAction { id: "a".into() })
    );
    assert_eq!(chat("app.action", json!({ "id": "a".repeat(129) })), None);
    assert_eq!(
        chat("pane.moveToMachine", json!({ "machine": "m", "session": "s" })),
        Some(ChatCall::MoveToMachine { machine: "m".into(), session: "s".into() })
    );
    assert_eq!(chat("pane.moveToMachine", json!({ "machine": "m" })), None);
    assert_eq!(
        chat("externalAccess.openSettings", json!({ "kind": "full_disk_access" })),
        Some(ChatCall::ExternalAccessOpenSettings { kind: "full_disk_access".into() })
    );
    assert_eq!(
        chat("externalAccess.openSettings", json!({ "kind": "full_disk_access", "x": 1 })),
        None
    );
    assert_eq!(chat("externalAccess.openSettings", json!({ "kind": "camera" })), None);
    assert_eq!(chat("externalAccess.openSettings", Value::Null), None);
    assert_eq!(
        chat("dictation.openSettings", json!({ "permission": "speechRecognition" })),
        Some(ChatCall::DictationOpenSettings { permission: "speechRecognition".into() })
    );
    assert_eq!(chat("dictation.openSettings", json!({ "permission": "camera" })), None);
}

#[test]
fn the_answer_names_the_op() {
    assert_eq!(
        serde_json::to_value(super::super::decode(
            &json!({ "method": "chats.resume", "params": { "ref": "r" } })
        ))
        .unwrap(),
        json!({ "case": "chat", "chat": { "op": "resumeChat", "reference": "r" } })
    );
}
