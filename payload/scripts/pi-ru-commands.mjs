#!/usr/bin/env node
/**
 * pi-ru-commands.mjs — русификация меню слэш-команд pi (то, что всплывает при нажатии "/").
 *
 * Что делает:
 *   1) находит АКТИВНЫЙ экземпляр pi: управляемую установку
 *      (~/.pi/agent/install/releases/<версия>) или глобальный npm-пакет;
 *   2) в бандле находит массив BUILTIN_SLASH_COMMANDS и переводит description у 24 команд;
 *   3) переводит описания команд встроенных расширений (mcp, llama) — в бандле и в dist/extensions;
 *   4) делает резервную копию каждого изменённого файла (<файл>.ru-orig), если её ещё нет.
 *
 * Скрипт идемпотентный. После обновления pi переводы слетают — запустите скрипт снова.
 * Если в новой версии pi появятся новые команды, скрипт покажет их как «БЕЗ ПЕРЕВОДА».
 *
 * Использование:
 *   node pi-ru-commands.mjs            # применить перевод
 *   node pi-ru-commands.mjs --check    # только показать, что будет сделано
 *   node pi-ru-commands.mjs --restore  # откатить перевод из .ru-orig
 *   node pi-ru-commands.mjs --package-dir <каталог пакета>   # явно указать пакет
 *   node pi-ru-commands.mjs --quiet    # только ошибки
 */

import fs from "node:fs";
import path from "node:path";

import { describeLayout, detectLayout } from "./pi-layout.mjs";
const BACKUP_SUFFIX = ".ru-orig";
const BT = "\x60"; // обратная кавычка

// [имя команды, английское описание, русское описание]
const BUILTIN = [
  ["settings",      "Open settings menu", "Открыть меню настроек"],
  ["model",         "Select model (opens selector UI)", "Выбрать модель (откроется окно выбора)"],
  ["tree",          "Navigate session tree (switch branches)", "Дерево сессии (переключение веток)"],
  ["thinking",      "Set thinking level", "Задать уровень размышлений"],
  ["scoped-models", "Enable/disable models for Ctrl+P cycling", "Модели для перебора по Ctrl+P: включить/отключить"],
  ["export",        "Export session (HTML default, or specify path: .html/.jsonl)", "Экспорт сессии (по умолчанию HTML; путь: .html/.jsonl)"],
  ["import",        "Import a JSONL session, preserving its ID and working directory", "Импорт сессии JSONL с сохранением её ID и рабочей папки"],
  ["share",         "Share session via a Radius artifact or a GitHub gist", "Поделиться сессией: артефакт Radius или GitHub gist"],
  ["bug",           "Report a bug to the Pi developers", "Сообщить об ошибке разработчикам Pi"],
  ["copy",          "Copy last agent message to clipboard", "Скопировать последнее сообщение агента в буфер обмена"],
  ["name",          "Set session display name", "Задать отображаемое имя сессии"],
  ["session",       "Show session info and stats", "Сведения и статистика сессии"],
  ["changelog",     "Show changelog entries", "Показать записи журнала изменений"],
  ["hotkeys",       "Show all keyboard shortcuts", "Показать все сочетания клавиш"],
  ["fork",          "Create a new fork from a previous user message", "Создать форк от прошлого сообщения пользователя"],
  ["clone",         "Duplicate the current session at the current position", "Дублировать текущую сессию в текущей позиции"],
  ["trust",         "Save project trust decision for future sessions", "Сохранить решение о доверии проекту для будущих сессий"],
  ["login",         "Configure provider authentication", "Настроить аутентификацию провайдера"],
  ["logout",        "Remove provider authentication", "Удалить аутентификацию провайдера"],
  ["new",           "Start a new session", "Начать новую сессию"],
  ["compact",       "Manually compact the session context", "Вручную сжать контекст сессии"],
  ["resume",        "Resume another session", "Продолжить другую сессию"],
  ["reload",        "Reload keybindings, extensions, skills, prompts, themes, and context files", "Перезагрузить клавиши, расширения, навыки, промпты, темы и контекст"],
];

// Команда quit в бандле записана шаблонной строкой, поэтому обрабатывается отдельно.
const QUIT_FROM = "description:" + BT + "Quit ${APP_NAME}" + BT;
const QUIT_TO   = "description:" + BT + "Выйти из ${APP_NAME}" + BT;
const QUIT_TEXT = "Выйти из ${APP_NAME}";
const QUIT_NAME = "quit";

// Описания команд встроенных расширений — заменяются как цельные строковые литералы.
const EXT = [
  ["Manage MCP servers: sign in, reconnect, enable or disable, and change exposure",
   "Управление MCP-серверами: вход, переподключение, вкл/выкл и доступ"],
  ["Manage llama.cpp router models", "Управление моделями llama.cpp router"],
];

const CHECK = process.argv.includes("--check");
const RESTORE = process.argv.includes("--restore");
const QUIET = process.argv.includes("--quiet");
if (QUIET) console.log = () => {};

function argValue(names) {
  for (let i = 0; i < process.argv.length; i += 1) {
    const arg = process.argv[i];
    for (const name of names) {
      if (arg === name && process.argv[i + 1]) return process.argv[i + 1];
      if (arg.startsWith(name + "=")) return arg.slice(name.length + 1);
    }
  }
  return "";
}

// Куда именно писать перевод. Управляемая установка pi (releases/<версия>) —
// это отдельный каталог на каждую версию, поэтому «правильного» пути заранее
// нет: его надо определять. Логика — в pi-layout.mjs.
function resolvePackageDir() {
  const explicit = argValue(["--package-dir", "--pkg"]);
  if (explicit) {
    const dir = path.resolve(explicit);
    if (fs.existsSync(path.join(dir, "package.json"))) return { pkgDir: dir, layout: null, explicit: true };
    throw new Error("В каталоге нет package.json: " + dir);
  }
  const layout = detectLayout();
  if (layout.kind === "none") {
    throw new Error(
      "Не найден установленный pi.\n" +
        "Установите официальный pi: powershell -c \"irm https://pi.dev/install.ps1 | iex\"\n" +
        "Затем повторите установку сборки.",
    );
  }
  return { pkgDir: layout.pkgDir, layout, explicit: false };
}

function findChunk(pkgDir) {
  const dir = path.join(pkgDir, "dist", "bundle", "chunks");
  if (!fs.existsSync(dir)) throw new Error("Нет каталога " + dir);
  for (const name of fs.readdirSync(dir)) {
    if (!name.endsWith(".js")) continue;
    const file = path.join(dir, name);
    if (fs.readFileSync(file, "utf8").includes("BUILTIN_SLASH_COMMANDS=[")) return file;
  }
  throw new Error("Не найден бандл с BUILTIN_SLASH_COMMANDS в " + dir);
}

function readBlock(file) {
  const text = fs.readFileSync(file, "utf8");
  const start = text.indexOf("BUILTIN_SLASH_COMMANDS=[");
  const end = text.indexOf("];", start);
  return text.slice(start, end + 2);
}

function backup(file) {
  const bak = file + BACKUP_SUFFIX;
  if (fs.existsSync(bak)) return false;
  fs.copyFileSync(file, bak);
  return true;
}

function auditBlock(block) {
  const known = new Set(BUILTIN.map((x) => x[2]));
  known.add(QUIT_TEXT);
  const out = [];
  const re = /name:"([^"]+)",description:(?:"([^"]*)"|\x60([^\x60]*)\x60)/g;
  let m;
  while ((m = re.exec(block))) {
    const desc = m[2] !== undefined ? m[2] : m[3];
    if (!known.has(desc)) out.push(m[1] + " — " + desc);
  }
  return out;
}

function translateBuiltinChunk(file) {
  const text = fs.readFileSync(file, "utf8");
  const start = text.indexOf("BUILTIN_SLASH_COMMANDS=[");
  if (start < 0) throw new Error("Нет блока BUILTIN_SLASH_COMMANDS");
  const end = text.indexOf("];", start);
  if (end < 0) throw new Error("Нет конца блока BUILTIN_SLASH_COMMANDS");
  let block = text.slice(start, end + 2);
  const report = { applied: [], already: [], missing: [] };

  for (const [name, en, ru] of BUILTIN) {
    const from = "description:\"" + en + "\"";
    const to = "description:\"" + ru + "\"";
    if (block.includes(from)) { block = block.split(from).join(to); report.applied.push(name); }
    else if (block.includes(to)) { report.already.push(name); }
    else { report.missing.push(name); }
  }

  if (block.includes(QUIT_FROM)) { block = block.split(QUIT_FROM).join(QUIT_TO); report.applied.push(QUIT_NAME); }
  else if (block.includes(QUIT_TO)) { report.already.push(QUIT_NAME); }
  else { report.missing.push(QUIT_NAME); }

  const out = text.slice(0, start) + block + text.slice(end + 2);
  if (!CHECK && report.applied.length) {
    backup(file);
    fs.writeFileSync(file, out, "utf8");
  }
  return report;
}

function translateExt(file) {
  let text = fs.readFileSync(file, "utf8");
  const report = { applied: [], already: [] };
  for (const [en, ru] of EXT) {
    if (text.includes(ru)) { report.already.push(ru.slice(0, 32)); continue; }
    if (text.includes(en)) { text = text.split(en).join(ru); report.applied.push(ru.slice(0, 32)); }
  }
  if (!CHECK && report.applied.length) {
    backup(file);
    fs.writeFileSync(file, text, "utf8");
  }
  return report;
}

function restoreAll(files) {
  let restored = 0;
  for (const f of files) {
    const bak = f + BACKUP_SUFFIX;
    if (fs.existsSync(bak)) { fs.copyFileSync(bak, f); restored++; console.log("восстановлен: " + f); }
  }
  console.log("Итог: восстановлено файлов — " + restored);
}

function main() {
  let resolved;
  try {
    resolved = resolvePackageDir();
  } catch (e) {
    console.error("   !   " + e.message);
    process.exit(2);
  }
  const pkgDir = resolved.pkgDir;
  const layout = resolved.layout;
  console.log("Пакет pi: " + pkgDir);
  if (layout) console.log("Установка: " + describeLayout(layout));

  let chunk;
  try {
    chunk = findChunk(pkgDir);
  } catch (e) {
    console.error("   !   " + e.message);
    if (layout) {
      console.error("       Активный pi: " + layout.version + " (" + layout.kind + ")");
      console.error("       Нужен pi 1.9+ на Node 22.19+ — в старых сборках (0.7x) нет dist/bundle/chunks,");
      console.error("       поэтому переводить нечего. Обновите Node и установите официальный pi.");
    }
    process.exit(3);
  }
  console.log("Бандл: " + path.basename(chunk));

  const extFiles = [
    path.join(pkgDir, "dist", "extensions", "mcp", "index.js"),
    path.join(pkgDir, "dist", "extensions", "llama", "index.js"),
    chunk,
  ].filter((f) => fs.existsSync(f));

  if (RESTORE) {
    restoreAll([chunk, ...extFiles.filter((f) => f !== chunk)]);
    return;
  }

  const r = translateBuiltinChunk(chunk);
  console.log("");
  console.log("Встроенные команды (/):");
  console.log("  переведено: " + r.applied.length + " из " + (BUILTIN.length + 1));
  if (r.already.length) console.log("  уже переведено: " + r.already.join(", "));
  if (r.missing.length) console.log("  НЕ НАЙДЕНО (формулировка изменилась): " + r.missing.join(", "));

  const leftovers = auditBlock(readBlock(chunk));
  if (leftovers.length) console.log("  БЕЗ ПЕРЕВОДА (новые команды?): " + leftovers.join(" | "));
  else console.log("  все описания в меню — на русском");

  console.log("");
  console.log("Команды расширений (mcp, llama):");
  for (const f of extFiles) {
    const rr = translateExt(f);
    console.log("  " + path.relative(pkgDir, f) + ": переведено " + rr.applied.length + ", уже " + rr.already.length);
  }

  console.log("");
  if (CHECK) console.log("Режим --check: файлы не изменялись.");
  else console.log("Готово. Перезапустите pi — меню по \"/\" будет на русском.");
}

main();
