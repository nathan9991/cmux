//! The chat list's and the agents' host ops: open, resume and watch a chat,
//! a chat's avatar, the mini player, the Chief's face, the project list and
//! icon, the folder a chat uses, a move to another machine and the settings
//! pages the page may open. The checks are the Swift decoder's
//! (`AgentPaneRequest+Decoding.swift`), pinned in `host_op_chats_tests.rs`.

use serde::Serialize;
use serde_json::{Map, Value};

use super::pane::{MAXIMUM_OPEN_TAB_TEXT, characters, prefix};

/// The methods this file decodes.
pub const CHAT_METHODS: [&str; 17] = [
    "workspace.useFolder",
    "project.list",
    "project.icon",
    "agent.avatar",
    "agent.avatar.set",
    "agent.avatar.remove",
    "agent.mini",
    "agent.mini.show",
    "chief.face",
    "chats.open",
    "chats.resume",
    "chats.openInTerminal",
    "chats.watch",
    "app.action",
    "pane.moveToMachine",
    "externalAccess.openSettings",
    "dictation.openSettings",
];

/// One chat ask, checked.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "op", rename_all = "camelCase")]
pub enum ChatCall {
    UseFolder {
        cwd: String,
        confirm: bool,
    },
    ListProjects {
        query: Option<String>,
    },
    ProjectIcon {
        cwd: String,
    },
    AgentAvatar {
        session: String,
    },
    SetAgentAvatar {
        session: String,
    },
    RemoveAgentAvatar {
        session: String,
    },
    MiniSubject,
    /// `session` none: the Chief.
    ShowInMini {
        session: Option<String>,
    },
    ChiefFace {
        chief: String,
    },
    OpenChat {
        key: String,
    },
    ResumeChat {
        reference: String,
    },
    OpenChatInTerminal {
        key: String,
    },
    WatchChat {
        key: String,
    },
    AppAction {
        id: String,
    },
    MoveToMachine {
        machine: String,
        session: String,
    },
    /// `kind`: `files_and_folders` or `full_disk_access`.
    ExternalAccessOpenSettings {
        kind: String,
    },
    /// `permission`: `microphone` or `speechRecognition`.
    DictationOpenSettings {
        permission: String,
    },
}

/// Decodes one chat method; `None` refuses it (or names no chat method).
pub fn decode(method: &str, params: Option<&Map<String, Value>>) -> Option<ChatCall> {
    let get = |key: &str| params.and_then(|object| object.get(key));
    let string = |key: &str| get(key).and_then(Value::as_str);
    let session = |key: &str| {
        string(key).filter(|session| !session.is_empty() && session.len() <= 256).map(str::to_owned)
    };
    let chat_key = |key: &str| {
        string(key).filter(|chat| chat.contains(':') && characters(chat) <= 512).map(str::to_owned)
    };
    Some(match method {
        "workspace.useFolder" => ChatCall::UseFolder {
            cwd: string("cwd").filter(|cwd| cwd.len() <= MAXIMUM_OPEN_TAB_TEXT)?.to_owned(),
            confirm: get("confirm").and_then(Value::as_bool) == Some(true),
        },
        "project.list" => {
            ChatCall::ListProjects { query: string("query").map(|query| prefix(query, 512)) }
        }
        "project.icon" => ChatCall::ProjectIcon {
            cwd: string("cwd").filter(|cwd| cwd.starts_with('/') && cwd.len() <= 4096)?.to_owned(),
        },
        "agent.avatar" => ChatCall::AgentAvatar { session: session("sessionId")? },
        "agent.avatar.set" => ChatCall::SetAgentAvatar { session: session("sessionId")? },
        "agent.avatar.remove" => ChatCall::RemoveAgentAvatar { session: session("sessionId")? },
        "agent.mini" => ChatCall::MiniSubject,
        "agent.mini.show" => match string("sessionId") {
            None => ChatCall::ShowInMini { session: None },
            Some(_) => ChatCall::ShowInMini { session: Some(session("sessionId")?) },
        },
        "chief.face" => ChatCall::ChiefFace {
            chief: string("chief").filter(|chief| is_chief_id(chief))?.to_owned(),
        },
        "chats.open" => ChatCall::OpenChat { key: chat_key("key")? },
        "chats.resume" => ChatCall::ResumeChat {
            reference: string("ref")
                .filter(|reference| !reference.trim().is_empty() && reference.len() <= 4096)?
                .to_owned(),
        },
        "chats.openInTerminal" => ChatCall::OpenChatInTerminal { key: chat_key("key")? },
        "chats.watch" => ChatCall::WatchChat { key: chat_key("key")? },
        "app.action" => ChatCall::AppAction {
            id: string("id").filter(|id| !id.is_empty() && characters(id) <= 128)?.to_owned(),
        },
        "pane.moveToMachine" => {
            let short = |key: &str| {
                string(key)
                    .filter(|value| !value.is_empty() && characters(value) <= 256)
                    .map(str::to_owned)
            };
            ChatCall::MoveToMachine { machine: short("machine")?, session: short("session")? }
        }
        "externalAccess.openSettings" => {
            let object = params?;
            let kind = string("kind")
                .filter(|kind| matches!(*kind, "files_and_folders" | "full_disk_access"))?;
            if object.len() != 1 {
                return None;
            }
            ChatCall::ExternalAccessOpenSettings { kind: kind.to_owned() }
        }
        "dictation.openSettings" => ChatCall::DictationOpenSettings {
            permission: string("permission")
                .filter(|permission| matches!(*permission, "microphone" | "speechRecognition"))?
                .to_owned(),
        },
        _ => return None,
    })
}

/// A Chief's participant id (acpmux `fromChief`): `agent_` and a short token,
/// 7 to 64 bytes of ASCII letters, digits, `_` and `-`.
pub fn is_chief_id(chief: &str) -> bool {
    chief.starts_with("agent_")
        && (7..=64).contains(&chief.len())
        && chief.bytes().all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
}

#[cfg(test)]
#[path = "host_op_chats_tests.rs"]
mod tests;
