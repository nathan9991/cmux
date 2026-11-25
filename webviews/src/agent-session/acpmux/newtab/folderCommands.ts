// The New Tab's `/` menu lists its agent's commands for the page's folder, from a deferred chat that
// takes as long as the agent's start to answer (Claude Code with many plugins: about 12 s). Each
// New Tab is a new page, so the page's own memory never has them. The last list for an agent and
// folder is kept here, in the pages' shared storage, so a New Tab lists it at once; the deferred
// chat's answer replaces it (NewTabScreen).
import type { SlashCommand } from "../slashCommands";

const STORAGE_KEY = "cmux.newtab.folderCommands.v1";
/// Folders kept, the newest first; an older one goes.
const MAX_FOLDERS = 8;
/// Commands kept per folder, and the length of each description: a list is a few dozen KB at most.
const MAX_COMMANDS = 400;
const MAX_DESCRIPTION = 240;

type Entry = { key: string; commands: SlashCommand[] };

const keyOf = (harness: string, folder: string | undefined) => `${harness}\u0000${folder ?? ""}`;

function read(): Entry[] {
  try {
    const parsed: unknown = JSON.parse(globalThis.localStorage?.getItem(STORAGE_KEY) ?? "[]");
    return Array.isArray(parsed)
      ? parsed.filter(
          (entry): entry is Entry =>
            typeof entry === "object" &&
            entry !== null &&
            typeof (entry as Entry).key === "string" &&
            Array.isArray((entry as Entry).commands),
        )
      : [];
  } catch {
    return [];
  }
}

/// The agent's own commands (skills, prompts, its built-ins) only: cmux's, the extensions' and the
/// saved prompts come from the page itself.
function agentsOwn(commands: readonly SlashCommand[]): SlashCommand[] {
  return commands
    .filter((command) => command.source === "agent" || command.source === "skill" || command.source === "prompt")
    .slice(0, MAX_COMMANDS)
    .map((command) => ({
      name: command.name,
      description: command.description.slice(0, MAX_DESCRIPTION),
      source: command.source,
      ...(command.hint ? { hint: command.hint } : {}),
    }));
}

/// The commands `harness` last listed for `folder`, or undefined.
export function folderCommands(harness: string, folder: string | undefined): SlashCommand[] | undefined {
  const key = keyOf(harness, folder);
  return read().find((entry) => entry.key === key)?.commands;
}

/// Keeps the agent's commands of `commands` as what `harness` lists for `folder`. Nothing when it
/// has none, so a list that is still loading never replaces a kept one.
export function rememberFolderCommands(harness: string, folder: string | undefined, commands: readonly SlashCommand[]) {
  const own = agentsOwn(commands);
  if (own.length === 0) return;
  const key = keyOf(harness, folder);
  const kept = read().filter((entry) => entry.key !== key);
  try {
    globalThis.localStorage?.setItem(
      STORAGE_KEY,
      JSON.stringify([{ key, commands: own }, ...kept].slice(0, MAX_FOLDERS)),
    );
  } catch {
    // A full or blocked storage keeps nothing: the menu waits for the agent as before.
  }
}

/// `listed` with the kept commands of `harness` for `folder` after it, while `listed` has none of
/// the agent's own (the deferred chat has not answered yet).
export function withFolderCommands(
  listed: readonly SlashCommand[],
  kept: readonly SlashCommand[] | undefined,
): readonly SlashCommand[] {
  if (!kept?.length || agentsOwn(listed).length > 0) return listed;
  return [...listed, ...kept];
}
