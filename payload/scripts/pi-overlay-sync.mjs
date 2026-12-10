#!/usr/bin/env node
/**
 * pi-overlay-sync.mjs — накатывает нашу надстройку поверх официального pi.
 *
 * Схема установки (два слоя):
 *   слой 0 — официальный pi (его ставит и обновляет pi.dev, команда `pi update`);
 *   слой 1 — наша сборка: расширения, скрипты, навыки и русское меню.
 *
 * Слой 1 почти весь лежит в ~/.pi/agent и обновлением pi не затрагивается.
 * Единственное исключение — русское меню: перевод живёт внутри пакета pi
 * (dist/bundle/chunks), а официальное обновление ставит новый каталог релиза,
 * и перевод в нём, естественно, английский.
 *
 * Поэтому после каждого обновления pi надо один раз «донакатить» перевод.
 * Этим и занимается скрипт: сравнивает версию активного pi с записанной в
 * ~/.pi/agent/overlay-state.json и, если они разошлись, заново применяет
 * перевод к текущему релизу. Скрипт идемпотентный.
 *
 * Кто вызывает:
 *   - install.ps1 / install.sh           (после установки официального pi)
 *   - pi-self-update.ps1 / .sh           (после обновления сборки)
 *   - build-info.ts, событие session_start — если pi обновился сам
 *
 * Использование:
 *   node pi-overlay-sync.mjs            # применить, если нужно
 *   node pi-overlay-sync.mjs --force    # применить заново
 *   node pi-overlay-sync.mjs --quiet    # без вывода (для запуска из pi)
 *   node pi-overlay-sync.mjs --json     # состояние в JSON
 *
 * Код возврата: 0 — надстройка на месте, 1 — не удалось, 2 — pi не найден.
 */

import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";

import { OVERLAY_TAG, agentDir, describeLayout, detectLayout, readJson, scriptsDir } from "./pi-layout.mjs";

const FORCE = process.argv.includes("--force");
const QUIET = process.argv.includes("--quiet");
const JSON_OUT = process.argv.includes("--json");
const say = (text) => {
  if (!QUIET && !JSON_OUT) console.log(text);
};

const layout = detectLayout();
const agent = agentDir();
const stateFile = path.join(agent, "overlay-state.json");

function readState() {
  const state = readJson(stateFile, null);
  return state && typeof state === "object" ? state : null;
}

function writeState(value) {
  try {
    fs.mkdirSync(agent, { recursive: true });
    fs.writeFileSync(stateFile, JSON.stringify(value, null, 2) + "\n", "utf8");
  } catch (e) {
    say("   !   не удалось записать " + stateFile + ": " + e.message);
  }
}

if (layout.kind === "none") {
  console.error("   !   pi не найден: сначала установите официальный pi (https://pi.dev).");
  process.exit(2);
}

const state = readState();
const upToDate =
  !FORCE &&
  state &&
  state.piVersion === layout.version &&
  state.overlay === OVERLAY_TAG &&
  state.status === "ok";

if (upToDate) {
  if (JSON_OUT) {
    console.log(JSON.stringify({ synced: true, piVersion: layout.version, layout: layout.kind, state }, null, 2));
  } else {
    say("   OK  надстройка уже накатана на pi " + layout.version);
  }
  process.exit(0);
}

// Перевод применяем теми же скриптами, что и установщик, — одна реализация.
// Ищем рядом с собой (работа из репозитория), затем в ~/.pi/agent/scripts.
//   pi-ru-commands.mjs — описания в меню по «/»;
//   pi-ru-ui.mjs       — строки всего интерфейса и версия сборки в шапке.
const here = path.dirname(fileURLToPath(import.meta.url));
function scriptPath(name) {
  const nextToMe = path.join(here, name);
  if (fs.existsSync(nextToMe)) return nextToMe;
  const installed = path.join(scriptsDir(), name);
  return fs.existsSync(installed) ? installed : "";
}

const ruScript = scriptPath("pi-ru-commands.mjs");
if (!ruScript) {
  console.error("   !   не найден pi-ru-commands.mjs — переустановите сборку.");
  process.exit(1);
}
const uiScript = scriptPath("pi-ru-ui.mjs");

say(
  "   надстройка: pi " +
    layout.version +
    (FORCE ? " — применяю заново (--force)" : " — перевод ещё не накатан, применяю"),
);

function runScript(script) {
  return spawnSync(process.execPath, [script, "--package-dir", layout.pkgDir], {
    encoding: "utf8",
    windowsHide: true,
  });
}

const run = runScript(ruScript);
const output = String(run.stdout || "") + String(run.stderr || "");
let missing = [];
const missingLine = output.split(/\r?\n/).find((line) => line.includes("БЕЗ ПЕРЕВОДА"));
if (missingLine) {
  // «  БЕЗ ПЕРЕВОДА (новые команды?): settings — … | model — …» → [settings, model]
  missing = missingLine
    .slice(missingLine.indexOf(":") + 1)
    .split("|")
    .map((part) => part.split("—")[0].trim())
    .filter(Boolean);
}

// Интерфейс: необязательный шаг — в старых установках его может не быть.
const uiRun = uiScript ? runScript(uiScript) : null;
const uiFailed = uiRun !== null && uiRun.status !== 0;

if (run.status !== 0) {
  console.error("   !   перевод не применился к pi " + layout.version + " (код " + run.status + ")");
  if (!QUIET) console.error(output.trim());
  if (run.status === 3) {
    console.error("       У этого pi нет dist/bundle/chunks — это старая версия (0.7x).");
    console.error("       Нужен pi 1.9+ на Node 22.19+: обновите Node и запустите установщик снова.");
  }
  writeState({
    piVersion: layout.version,
    overlay: OVERLAY_TAG,
    status: "failed",
    exitCode: run.status,
    appliedAt: new Date().toISOString(),
  });
  process.exit(1);
}
if (uiFailed) {
  const uiOutput = String(uiRun.stdout || "") + String(uiRun.stderr || "");
  console.error("   !   перевод интерфейса не применился (код " + uiRun.status + ")");
  if (!QUIET) console.error(uiOutput.trim());
}

writeState({
  piVersion: layout.version,
  pkgDir: layout.pkgDir,
  layout: layout.kind,
  overlay: OVERLAY_TAG,
  status: uiFailed ? "partial" : "ok",
  menu: "ok",
  ui: uiScript ? (uiFailed ? "failed" : "ok") : "missing",
  untranslated: missing,
  appliedAt: new Date().toISOString(),
});

if (JSON_OUT) {
  console.log(
    JSON.stringify(
      {
        synced: true,
        piVersion: layout.version,
        layout: describeLayout(layout),
        untranslated: missing,
        uiTranslation: uiScript ? (uiFailed ? "failed" : "ok") : "missing",
      },
      null,
      2,
    ),
  );
} else {
  say("   OK  надстройка накатана на pi " + layout.version + " — меню по \"/\" на русском");
  if (missing.length) say("       новые команды без перевода: " + missing.join(", "));
}
process.exit(uiFailed ? 1 : 0);
