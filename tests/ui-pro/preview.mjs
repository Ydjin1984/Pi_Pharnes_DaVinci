#!/usr/bin/env node
/**
 * tests/ui-pro/preview.mjs — «снимок экрана» без терминала.
 *
 * Зачем: TUI pi нельзя отрисовать в обычном CI (нет PTY), а посмотреть, как
 * выглядит закреплённая панель и футер на разной ширине, нужно. Скрипт берёт
 * НАСТОЯЩИЕ компоненты pi-tui и НАШИ фабрики панели/футера из ui-pro, собирает
 * кадр и печатает его без ANSI — как скриншот, только текстом.
 *
 * Это не замена ручной проверке в Windows Terminal/SSH: раскладку TUI (где
 * именно стоит widgetContainerAbove) он не проверяет — это делают тесты
 * (placement "aboveEditor") и живой запуск.
 *
 * Запуск:
 *   node tests/ui-pro/preview.mjs              # ширина 110
 *   node tests/ui-pro/preview.mjs --width=64   # уже
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";

import { detectLayout } from "../../payload/scripts/pi-layout.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, "..", "..");
const EXT_DIR = path.join(ROOT, "payload", "extensions", "ui-pro");

const widthArg = process.argv.find((arg) => arg.startsWith("--width="));
const WIDTH = Math.max(20, Number(widthArg ? widthArg.split("=")[1] : 110) || 110);

const layout = detectLayout();
if (!layout || !layout.pkgDir) {
  console.log("pi не найден — предпросмотр требует установленный pi (1.9+).");
  process.exit(0);
}

const requireFromPi = createRequire(path.join(layout.pkgDir, "package.json"));
const tuiEntry = requireFromPi.resolve("@earendil-works/pi-tui");
const tui = await import(pathToFileURL(tuiEntry).href);
const jitiEntry = pathToFileURL(requireFromPi.resolve("jiti")).href;
const { createJiti } = await import(jitiEntry);

const jiti = createJiti(pathToFileURL(path.join(EXT_DIR, "package.json")).href, {
  moduleCache: false,
  alias: { "@earendil-works/pi-tui": tuiEntry },
});
const factory = await jiti.import(path.join(EXT_DIR, "index.ts"), { default: true });

const handlers = new Map();
const commands = new Map();
const fakePi = {
  on(name, handler) {
    const list = handlers.get(name) ?? [];
    list.push(handler);
    handlers.set(name, list);
    return () => {};
  },
  registerCommand(name, definition) {
    commands.set(name, definition);
  },
};

factory(fakePi);

const state = { footerFactory: null, panelFactory: null, panelPlacement: null, notifies: [] };
const ctx = {
  mode: "tui",
  cwd: process.cwd(),
  model: { id: "Kibborg_Flash_v5.7", provider: "local", reasoning: true, contextWindow: 262000 },
  thinkingLevel: "medium",
  sessionManager: {
    getCwd: () => path.join(os.homedir(), "RUNNING_PROJECTS", "davinci-ai-garage"),
    getSessionId: () => "preview",
    getLeafId: () => "leaf",
    getEntryCount: () => 3,
    getSessionName: () => undefined,
    getEntries: () => [
      { type: "message", message: { role: "assistant", usage: { input: 43000, output: 2100, cacheRead: 448000, cacheWrite: 0, cost: { total: 0 } } } },
    ],
  },
  getContextUsage: () => ({ tokens: 45200, percent: 17.2, contextWindow: 262000 }),
  ui: {
    setFooter: (f) => { state.footerFactory = f; },
    setWidget: (key, content, options) => {
      if (key !== "davinci-panel") return;
      state.panelFactory = content;
      state.panelPlacement = options?.placement ?? null;
    },
    notify: (text) => state.notifies.push(String(text)),
  },
};

for (const handler of handlers.get("session_start") ?? []) await handler({ reason: "startup" }, ctx);

// --demo: показываем панель «в работе» — так видно все три строки с данными.
if (process.argv.includes("--demo")) {
  const emit = async (name, event) => {
    for (const handler of handlers.get(name) ?? []) await handler(event, ctx);
  };
  await emit("agent_start", {});
  await emit("tool_execution_start", { toolCallId: "d1", toolName: "read", args: { path: "README.md" } });
  await emit("tool_execution_end", { toolCallId: "d1", toolName: "read", durationMs: 120, args: { path: "README.md" } });
  await emit("tool_execution_start", { toolCallId: "d2", toolName: "edit", args: { path: "README.md" } });
  await emit("tool_execution_end", {
    toolCallId: "d2",
    toolName: "edit",
    durationMs: 8,
    args: { path: "README.md", edits: [{ oldText: "a\nb", newText: "a\nb\nc\nd" }] },
  });
  await emit("tool_execution_start", { toolCallId: "d3", toolName: "mcp__context7__query" });
  await emit("tool_execution_end", { toolCallId: "d3", toolName: "mcp__context7__query", durationMs: 60, isError: true });
  await emit("tool_execution_start", { toolCallId: "d4", toolName: "bash", args: { command: "npm test" } });
  await emit("tool_execution_end", { toolCallId: "d4", toolName: "bash", durationMs: 42 });
}

const theme = {
  fg: (token, text) => (token === "accent" ? "\u001b[36m" + text + "\u001b[39m" : text),
  bg: (_t, text) => text,
  bold: (text) => "\u001b[1m" + text + "\u001b[22m",
  italic: (text) => text,
  underline: (text) => text,
  strikethrough: (text) => text,
  style: (text, options) => (options?.bold ? "\u001b[1m" + text + "\u001b[22m" : text),
};

const strip = (text) => tui.stripTerminalSequences(String(text));
const requestRender = () => {};

const frame = [];
const pad = () => frame.push("");

// Панель — так, как её отдаёт setWidget в widgetContainerAbove.
if (state.panelFactory) {
  const panel = state.panelFactory({ requestRender }, theme);
  for (const line of panel.render(WIDTH)) frame.push(strip(line));
  pad();
}

// Немного чата: заголовок пользователя, ответ с кодом и списком.
frame.push(strip(theme.fg ? "\u001b[2m❯ Запусти установку и покажи версию\u001b[22m" : "❯ Запусти установку и покажи версию"));
pad();
if (state.footerFactory) {
  const mdTheme = {
    heading: (text) => text,
    link: (text) => text,
    linkUrl: (text) => text,
    code: (text) => text,
    codeBlock: (text) => text,
    codeBlockBorder: (text) => text,
    quote: (text) => text,
    quoteBorder: (text) => text,
    hr: (text) => text,
    listBullet: (text) => text,
    bold: (text) => text,
    italic: (text) => text,
    strikethrough: (text) => text,
    underline: (text) => text,
  };
  const markdown = new tui.Markdown(
    "Проверил сборку:\n\n```bash\nnode payload/scripts/check-version.mjs\n```\n\n- версия 2.8.1\n- панель закреплена\n",
    1,
    0,
    mdTheme,
  );
  for (const line of markdown.render(WIDTH)) frame.push(strip(line));
}
pad();

// Строка ввода и футер (наш, из расширения).
frame.push(strip("─".repeat(Math.min(WIDTH, 100))));
frame.push(strip("❯ "));
if (state.footerFactory) {
  const footer = state.footerFactory({ requestRender }, theme, {
    getGitBranch: () => "main",
    getExtensionStatuses: () => new Map(),
    getAvailableProviderCount: () => 1,
    onBranchChange: () => () => {},
  });
  for (const line of footer.render(WIDTH)) frame.push(strip(line));
}

const rendered = frame.map((line) => line.replace(/\s+$/, ""));
const tooWide = rendered.filter((line) => tui.visibleWidth(line) > WIDTH);

console.log("");
console.log("  ui-pro: предпросмотр кадра " + WIDTH + "×" + rendered.length + " (widgets placement: " + state.panelPlacement + ")");
console.log("");
for (const line of rendered) console.log("  │" + line);
console.log("");
if (tooWide.length > 0) {
  console.log("  ! строк шире " + WIDTH + ": " + tooWide.length);
  process.exit(1);
}
console.log("  OK  все строки в пределах " + WIDTH + " символов");
