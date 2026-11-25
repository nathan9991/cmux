// The New Tab keeps each agent's commands per folder, so the next New Tab lists them at once instead
// of after the agent's deferred chat starts (about 12 s for Claude Code with many plugins).
import { afterEach, beforeEach, expect, test } from "bun:test";
import type { SlashCommand } from "../slashCommands";
import { folderCommands, rememberFolderCommands, withFolderCommands } from "./folderCommands";

const scope = globalThis as Record<string, unknown>;
let saved: unknown;

beforeEach(() => {
  saved = scope.localStorage;
  const items = new Map<string, string>();
  scope.localStorage = {
    getItem: (key: string) => items.get(key) ?? null,
    setItem: (key: string, value: string) => void items.set(key, value),
  };
});

afterEach(() => {
  if (saved === undefined) delete scope.localStorage;
  else scope.localStorage = saved;
});

const skill = (name: string): SlashCommand => ({ name, description: `${name} skill`, source: "skill" });
const cmux: SlashCommand = { name: "model", description: "Model", source: "cmux" };
const tool: SlashCommand = { name: "computer-use", description: "", source: "extension", insert: "@computer-use " };

test("an agent's commands are kept per agent and folder, without cmux's own", () => {
  rememberFolderCommands("claude", "/Users/you/cmux", [cmux, tool, skill("prime"), skill("emil-color")]);
  expect(folderCommands("claude", "/Users/you/cmux")?.map((command) => command.name)).toEqual(["prime", "emil-color"]);
  expect(folderCommands("claude", "/Users/you/other")).toBeUndefined();
  expect(folderCommands("codex", "/Users/you/cmux")).toBeUndefined();
  // A list with none of the agent's own (still loading) keeps the one there.
  rememberFolderCommands("claude", "/Users/you/cmux", [cmux]);
  expect(folderCommands("claude", "/Users/you/cmux")?.length).toBe(2);
});

test("only the newest eight folders are kept", () => {
  for (let index = 0; index < 10; index++) rememberFolderCommands("claude", `/f${index}`, [skill(`s${index}`)]);
  expect(folderCommands("claude", "/f9")).toBeDefined();
  expect(folderCommands("claude", "/f2")).toBeDefined();
  expect(folderCommands("claude", "/f1")).toBeUndefined();
  expect(folderCommands("claude", "/f0")).toBeUndefined();
});

test("the kept list fills in only until the agent's own list arrives", () => {
  const kept = [skill("prime")];
  expect(withFolderCommands([cmux], kept).map((command) => command.name)).toEqual(["model", "prime"]);
  expect(withFolderCommands([cmux, skill("fresh")], kept).map((command) => command.name)).toEqual(["model", "fresh"]);
  expect(withFolderCommands([cmux], undefined)).toEqual([cmux]);
});
