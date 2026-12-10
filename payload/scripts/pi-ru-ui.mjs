#!/usr/bin/env node
/**
 * pi-ru-ui.mjs — русификация интерфейса pi (TUI), а не только меню слэш-команд.
 *
 * Что делает:
 *   1) находит АКТИВНЫЙ экземпляр pi: управляемую установку
 *      (~/.pi/agent/install/releases/<версия>) или глобальный npm-пакет;
 *   2) в собранном бандле (dist/bundle/chunks/*.js) заменяет английские строки
 *      интерфейса на русские по таблице ru-ui.json, лежащей рядом со скриптом;
 *   3) подставляет в шапку версию нашей сборки (из ~/.pi/agent/build-version.json)
 *      вместо версии upstream pi;
 *   4) перед первой правкой сохраняет оригинал файла в <файл>.ru-orig.
 *
 * Скрипт идемпотентный. После обновления pi переводы слетают — запустите снова
 * (это делает pi-overlay-sync.mjs при старте pi).
 *
 * Использование:
 *   node pi-ru-ui.mjs            # применить перевод
 *   node pi-ru-ui.mjs --check    # показать, что будет сделано, ничего не меняя
 *   node pi-ru-ui.mjs --restore  # откатить перевод из .ru-orig
 *   node pi-ru-ui.mjs --verbose  # печатать каждую замену
 *   node pi-ru-ui.mjs --package-dir <каталог пакета>   # явно указать пакет
 *   node pi-ru-ui.mjs --quiet    # только ошибки
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

import { describeLayout, detectLayout } from "./pi-layout.mjs";

const BACKUP_SUFFIX = ".ru-orig";
const HERE = path.dirname(fileURLToPath(import.meta.url));
const TABLE_FILE = path.join(HERE, "ru-ui.json");

const CHECK = process.argv.includes("--check");
const RESTORE = process.argv.includes("--restore");
const VERBOSE = process.argv.includes("--verbose");
const QUIET = process.argv.includes("--quiet");

const log = QUIET ? () => {} : (text) => console.log(text);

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

function resolvePackageDir() {
  const explicit = argValue(["--package-dir", "--pkg"]);
  if (explicit) {
    const dir = path.resolve(explicit);
    if (fs.existsSync(path.join(dir, "package.json"))) return { pkgDir: dir, layout: null };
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
  return { pkgDir: layout.pkgDir, layout };
}

function loadTable() {
  const raw = fs.readFileSync(TABLE_FILE, "utf8").replace(/^\uFEFF/, "");
  const data = JSON.parse(raw);
  if (!Array.isArray(data.strings)) throw new Error("ru-ui.json: нет массива strings");
  // длинные фразы заменяем раньше коротких, иначе «Run bash command» съест
  // «Run bash command (excluded from context)»
  return data.strings.map((row) => ({
    en: row[0],
    ru: row[1],
    scope: row[2] === "all" ? "all" : "ui",
    mode: row[3] === "sub" ? "sub" : (String(row[0]).includes("${") ? "sub" : "lit"),
  })).sort((a, b) => b.en.length - a.en.length);
}

function bundleFiles(pkgDir) {
  const dir = path.join(pkgDir, "dist", "bundle", "chunks");
  if (!fs.existsSync(dir)) throw new Error("Нет каталога " + dir);
  return fs.readdirSync(dir).filter((n) => n.endsWith(".js")).map((n) => path.join(dir, n));
}

/** Бандл держит не-ASCII в виде \xXX и \uXXXX — готовим такой же вариант строки. */
function escapeNonAscii(s) {
  return String(s).replace(/[^\x20-\x7E]/g, (ch) => {
    const code = ch.codePointAt(0);
    if (code <= 0xFF) return "\\x" + code.toString(16).toUpperCase().padStart(2, "0");
    return "\\u" + code.toString(16).toUpperCase().padStart(4, "0");
  });
}

/** Пара заменяется только в виде цельного строкового литерала: "текст" или бэктик-текст. */
function replaceLiteral(text, from, to) {
  // В исходнике обратный слэш уже экранирован ровно так, как в таблице; добавляем
  // экранирование только для двойных кавычек.
  const q = (s) => s.replace(/"/g, '\\"');
  const pairs = [
    ['"' + q(from) + '"', '"' + q(to) + '"'],
    ['"' + escapeNonAscii(q(from)) + '"', '"' + escapeNonAscii(q(to)) + '"'],
    ["\u0060" + from + "\u0060", "\u0060" + to + "\u0060"],
    ["\u0060" + escapeNonAscii(from) + "\u0060", "\u0060" + escapeNonAscii(to) + "\u0060"],
  ];
  let count = 0;
  let out = text;
  for (const [a, b] of pairs) {
    const parts = out.split(a);
    if (parts.length > 1) { count += parts.length - 1; out = parts.join(b); }
  }
  return { text: out, count };
}

/**
 * Замена подстроки только по границам слова: иначе «Themes» превратит
 * getCustomThemesDir в getCustomТемыDir и сломает импорт.
 */
function replaceBounded(text, from, to) {
  if (!from) return { text, count: 0 };
  const isWord = (ch) => ch !== undefined && /[A-Za-z0-9_]/.test(ch);
  let out = "", count = 0, index = 0;
  while (true) {
    const i = text.indexOf(from, index);
    if (i < 0) { out += text.slice(index); break; }
    const before = i > 0 ? text[i - 1] : undefined;
    const after = text[i + from.length];
    if (isWord(before) || isWord(after)) {
      out += text.slice(index, i + from.length);
      index = i + from.length;
      continue;
    }
    out += text.slice(index, i) + to;
    count++;
    index = i + from.length;
  }
  return { text: out, count };
}

/** Строки-шаблоны (с интерполяцией) заменяются как подстрока с границами слова. */
function replaceSubstring(text, from, to) {
  if (!from) return { text, count: 0 };
  let out = text, count = 0;
  for (const [a, b] of [[from, to], [escapeNonAscii(from), escapeNonAscii(to)]]) {
    const res = replaceBounded(out, a, b);
    out = res.text; count += res.count;
  }
  return { text: out, count };
}

function hasEnglish(text, table) {
  for (const row of table) if (row.en && text.includes(row.en)) return true;
  return false;
}

/** Чанки интерфейса опознаём по стабильным ключам клавиш: их мы не переводим. */
function isUiChunk(text) {
  return (
    text.includes("app.interrupt") ||
    text.includes("tui.select.confirm") ||
    text.includes("DynamicBorder") ||
    text.includes("keyHint(") ||
    text.includes("app.model.cycleForward")
  );
}

function backup(file, beforeEdit, table) {
  const bak = file + BACKUP_SUFFIX;
  if (!fs.existsSync(bak)) { fs.copyFileSync(file, bak); return "создан"; }
  // pi обновился: файл снова английский — обновляем резервную копию
  if (hasEnglish(beforeEdit, table) && !hasEnglish(fs.readFileSync(bak, "utf8"), table)) {
    fs.copyFileSync(file, bak);
    return "обновлён";
  }
  return null;
}

function versionExpression() {
  return '(()=>{try{const bp=require("node:path").join(process.env.PI_CODING_AGENT_DIR||require("node:path").join(require("node:os").homedir(),".pi","agent"),"build-version.json");const bv=JSON.parse(require("node:fs").readFileSync(bp,"utf8").replace(/^\uFEFF/,"")).version;return bv||this.version}catch{return this.version}})()';
}

const VERSION_FROM = "v${this.version}";
const VERSION_MARK = "build-version.json";

function patchVersion(text) {
  if (text.includes(VERSION_MARK)) return { text, count: 0 };
  const parts = text.split(VERSION_FROM);
  if (parts.length === 1) return { text, count: 0 };
  const to = "v${" + versionExpression() + "}";
  return { text: parts.join(to), count: parts.length - 1 };
}

function restore(pkgDir) {
  let restored = 0;
  for (const file of bundleFiles(pkgDir)) {
    const bak = file + BACKUP_SUFFIX;
    if (!fs.existsSync(bak)) continue;
    if (CHECK) { log("  вернул бы " + path.basename(file)); continue; }
    fs.copyFileSync(bak, file);
    fs.unlinkSync(bak);
    restored++;
  }
  log(CHECK ? "Проверка отката завершена." : "Откат выполнен, файлов: " + restored);
}

function main() {
  const { pkgDir, layout } = resolvePackageDir();
  log("Пакет pi: " + pkgDir);
  if (layout) log("Установка: " + describeLayout(layout));
  if (!fs.existsSync(TABLE_FILE)) throw new Error("Нет таблицы переводов " + TABLE_FILE);
  const table = loadTable();
  log("Переводов в таблице: " + table.length);

  if (RESTORE) { restore(pkgDir); return; }
  if (CHECK) log("Режим проверки: файлы не изменяются.");

  const files = bundleFiles(pkgDir);
  const found = new Map(table.map((row) => [row.en, 0]));
  const seen = new Set();
  let total = 0, touched = 0, versionPatched = 0;

  // что вообще есть в этой версии pi — чтобы не ругаться на уже переведённое
  for (const file of files) {
    const original = fs.readFileSync(file, "utf8");
    const ui = isUiChunk(original);
    for (const row of table) {
      if (row.scope !== "all" && !ui) continue;
      if (original.includes(row.en) || (row.ru && original.includes(row.ru))) seen.add(row.en);
    }
  }

  for (const file of files) {
    const original = fs.readFileSync(file, "utf8");
    const ui = isUiChunk(original);
    let text = original, fileCount = 0;

    for (const row of table) {
      const { en, ru, scope, mode } = row;
      if (!en || en === ru) continue;
      if (scope !== "all" && !ui) continue;
      const res = mode === "sub" ? replaceSubstring(text, en, ru) : replaceLiteral(text, en, ru);
      if (res.count > 0) {
        text = res.text; fileCount += res.count;
        found.set(en, (found.get(en) || 0) + res.count);
        if (VERBOSE) log("  " + path.basename(file) + ": " + JSON.stringify(en));
      }
    }

    const v = patchVersion(text);
    if (v.count > 0) { text = v.text; versionPatched += v.count; fileCount += v.count; }

    if (text !== original) {
      touched++; total += fileCount;
      if (!CHECK) {
        const b = backup(file, original, table);
        fs.writeFileSync(file, text, "utf8");
        if (b) log("  " + path.basename(file) + ": резервная копия " + b);
      }
      log("  " + path.basename(file) + ": замен " + fileCount);
    }
  }

  const missed = [...found.entries()].filter(([en, n]) => n === 0 && !seen.has(en));
  if (missed.length) {
    log("");
    log("Не найдено в этой версии pi (" + missed.length + "):");
    for (const [en] of missed.slice(0, 40)) log("  - " + JSON.stringify(en.slice(0, 90)));
    if (missed.length > 40) log("  ... и ещё " + (missed.length - 40));
  }

  log("");
  log((CHECK ? "Будет замен: " : "Замен: ") + total + ", файлов: " + touched + ", версия сборки в шапке: " + versionPatched);
}

try {
  main();
} catch (e) {
  console.error("Ошибка: " + (e && e.message ? e.message : e));
  console.error("Подсказка: нужен pi 1.9+ на Node 22.19+. В старых сборках (0.7x) нет");
  console.error("dist/bundle/chunks — переводить нечего. Обновите Node и официальный pi.");
  process.exitCode = 1;
}
