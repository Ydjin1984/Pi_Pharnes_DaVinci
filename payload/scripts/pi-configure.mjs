#!/usr/bin/env node
/**
 * pi-configure.mjs — идемпотентная настройка pi под сборку Pi Pharnes DaVinci.
 *
 * Что делает:
 *   1) настраивает команду самообновления. Для старой npm-установки pi это
 *      selfUpdateCommand → наш pi-self-update; для управляемой установки
 *      (pi 1.9+, ~/.pi/agent/install) ключ, наоборот, УБИРАЕТСЯ: иначе pi
 *      перестаёт обновлять себя сам и `pi update` начинает ставить лишнюю
 *      npm-копию рядом (она затенена, меню остаётся английским);
 *   2) добавляет MCP-сервер context7 в mcp.json (если его там ещё нет);
 *   3) создаёт system-prompt.md и AGENTS.md, если их нет — существующие не трогает;
 *   4) создаёт models.json из шаблона, если его нет: провайдеры уже прописаны,
 *      остаётся вписать свои ключи вместо «Апикей».
 *
 * Использование:
 *   node pi-configure.mjs                    # применить
 *   node pi-configure.mjs --check            # только показать план
 *   node pi-configure.mjs --templates <dir>  # папка с mcp.json / system-prompt.md / AGENTS.md
 *   node pi-configure.mjs --no-hook          # не трогать settings.json
 *   node pi-configure.mjs --no-mcp           # не трогать mcp.json
 *   node pi-configure.mjs --no-context       # не создавать AGENTS.md / system-prompt.md
 *   node pi-configure.mjs --no-models        # не создавать models.json
 */

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { describeLayout, detectLayout } from "./pi-layout.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const argv = process.argv.slice(2);
const flag = (n) => argv.includes(n);
const opt = (n, d) => {
  const i = argv.indexOf(n);
  return i !== -1 && argv[i + 1] ? argv[i + 1] : d;
};

const CHECK = flag("--check");
const NO_HOOK = flag("--no-hook");
const NO_MCP = flag("--no-mcp");
const NO_CONTEXT = flag("--no-context");
const NO_MODELS = flag("--no-models");
const TEMPLATES = path.resolve(opt("--templates", path.join(HERE, "..", "config")));
const AGENT = process.env.PI_AGENT_DIR || path.join(os.homedir(), ".pi", "agent");

const isWin = process.platform === "win32";
const updaterName = isWin ? "pi-self-update.ps1" : "pi-self-update.sh";
const updaterPath = path.join(AGENT, "scripts", updaterName);

let changed = 0;

function ok(text) {
  changed += 1;
  console.log("   OK  " + text);
}
function skip(text) {
  console.log("   --  " + text);
}
function note(text) {
  console.log("       " + text);
}

function readJson(file, fallback) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    return fallback;
  }
}

function writeJson(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, JSON.stringify(value, null, 2) + "\n", "utf8");
}

function stamp() {
  return new Date().toISOString().replace(/[:.]/g, "-");
}

function backup(file) {
  const copy = file + ".bak-" + stamp();
  fs.copyFileSync(file, copy);
  return copy;
}

// --- 1. selfUpdateCommand -------------------------------------------------
// Схема из двух слоёв: официальный pi обновляется своим механизмом, наша
// надстройка накатывается поверх (pi-overlay-sync.mjs). Поэтому:
//   управляемая установка (pi 1.9+) — selfUpdateCommand НЕ ставим, а если он
//     остался от прежней установки — убираем, иначе pi не обновит себя сам;
//   npm-установка — оставляем прежнее поведение (наш скрипт ставит pi и
//     заново применяет перевод).
if (!NO_HOOK) {
  const settingsFile = path.join(AGENT, "settings.json");
  const settings = readJson(settingsFile, {});
  const layout = detectLayout();

  if (layout.kind === "managed" || layout.kind === "override") {
    if (!("selfUpdateCommand" in settings)) {
      skip("settings.json: selfUpdateCommand не нужен — pi обновляется сам (" + describeLayout(layout) + ")");
    } else if (CHECK) {
      ok("settings.json: убрать selfUpdateCommand — официальный pi обновляется командой pi update");
    } else {
      note("резервная копия: " + path.basename(backup(settingsFile)));
      delete settings.selfUpdateCommand;
      writeJson(settingsFile, settings);
      ok("settings.json: selfUpdateCommand убран — pi update снова обновляет сам pi");
      note("надстройка накатывается после обновления автоматически (pi-overlay-sync)");
    }
  } else if (layout.kind === "legacy") {
    const command = isWin
      ? ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", updaterPath, "{installSpec}", "{version}"]
      : ["bash", updaterPath, "{installSpec}", "{version}"];
    const current = JSON.stringify(settings.selfUpdateCommand || null);
    const wanted = JSON.stringify(command);

    if (current === wanted) {
      skip("settings.json: selfUpdateCommand уже настроен");
    } else if (CHECK) {
      ok("settings.json: прописать selfUpdateCommand → " + updaterName);
      note("сейчас: " + (settings.selfUpdateCommand ? JSON.stringify(settings.selfUpdateCommand) : "не задан"));
    } else {
      if (fs.existsSync(settingsFile)) {
        note("резервная копия: " + path.basename(backup(settingsFile)));
      }
      settings.selfUpdateCommand = command;
      writeJson(settingsFile, settings);
      ok("settings.json: pi update → " + updaterName);
    }
  } else {
    skip("settings.json: pi не найден — selfUpdateCommand не трогаю");
  }
} else {
  skip("settings.json: пропущено (--no-hook)");
}

// --- 2. MCP: context7 -----------------------------------------------------
if (!NO_MCP) {
  const templateFile = path.join(TEMPLATES, "mcp.json");
  const template = readJson(templateFile, { mcpServers: {} });
  const mcpFile = path.join(AGENT, "mcp.json");
  const mcp = readJson(mcpFile, { mcpServers: {} });
  mcp.mcpServers = mcp.mcpServers || {};

  const added = [];
  for (const [name, config] of Object.entries(template.mcpServers || {})) {
    if (!mcp.mcpServers[name]) {
      mcp.mcpServers[name] = config;
      added.push(name);
    }
  }

  if (added.length === 0) {
    skip("mcp.json: серверы из шаблона уже есть");
  } else if (CHECK) {
    ok("mcp.json: добавить " + added.join(", "));
  } else {
    if (fs.existsSync(mcpFile)) {
      note("резервная копия: " + path.basename(backup(mcpFile)));
    }
    writeJson(mcpFile, mcp);
    ok("mcp.json: добавлен " + added.join(", "));
  }
} else {
  skip("mcp.json: пропущено (--no-mcp)");
}

// --- 3. system-prompt.md и AGENTS.md --------------------------------------
if (!NO_CONTEXT) {
  for (const [name, title] of [
    ["system-prompt.md", "системные инструкции"],
    ["AGENTS.md", "правила агента"],
  ]) {
    const src = path.join(TEMPLATES, name);
    const dst = path.join(AGENT, name);
    if (!fs.existsSync(src)) {
      skip(name + ": шаблон не найден");
      continue;
    }
    if (fs.existsSync(dst)) {
      skip(name + ": уже есть — не трогаю");
      continue;
    }
    if (CHECK) {
      ok(name + ": создать (" + title + ")");
    } else {
      fs.mkdirSync(AGENT, { recursive: true });
      fs.copyFileSync(src, dst);
      ok(name + ": создан (" + title + ")");
    }
  }
} else {
  skip("AGENTS.md / system-prompt.md: пропущено (--no-context)");
}

// --- 4. models.json: провайдеры без ключей --------------------------------
// Новую машину не должно останавливать «No models available»: кладём шаблон
// с готовыми провайдерами и заглушками вместо ключей. Существующий файл
// не трогаем — там уже могут быть настоящие ключи.
if (!NO_MODELS) {
  const src = path.join(TEMPLATES, "models.template.json");
  const dst = path.join(AGENT, "models.json");
  if (!fs.existsSync(src)) {
    skip("models.json: шаблон models.template.json не найден");
  } else if (fs.existsSync(dst)) {
    skip("models.json: уже есть — не трогаю");
  } else if (CHECK) {
    ok("models.json: создать из шаблона (вписать ключи вместо «Апикей»)");
  } else {
    fs.mkdirSync(AGENT, { recursive: true });
    fs.copyFileSync(src, dst);
    ok("models.json: создан из шаблона");
    note("ключи: откройте " + dst);
    note("и замените «Апикей» на свои API-ключи, затем: pi --list-models");
  }
} else {
  skip("models.json: пропущено (--no-models)");
}

console.log("");
if (CHECK) {
  console.log("  Проверка: изменений было бы " + changed + ".");
} else if (changed === 0) {
  console.log("  Всё уже настроено — ничего не изменено.");
} else {
  console.log("  Готово: изменений " + changed + ".");
}
