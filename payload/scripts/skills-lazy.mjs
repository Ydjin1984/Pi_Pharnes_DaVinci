#!/usr/bin/env node
/**
 * skills-lazy.mjs — держит в контексте только базовые навыки, остальные прячет
 * от автоматического выбора (disable-model-invocation: true) и собирает индекс.
 *
 *   node skills-lazy.mjs --dry-run   # показать план
 *   node skills-lazy.mjs             # применить
 *   node skills-lazy.mjs --restore   # снять метку со всех и удалить индекс
 */
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const HOME = os.homedir();
const DIRS = [path.join(HOME, ".pi", "agent", "skills"), path.join(HOME, ".agents", "skills")];
const INDEX_FILE = path.join(HOME, ".dsh", "skills-index.md");
const MARK = "disable-model-invocation";
const BACKUP_DIR = path.join(HOME, ".dsh", "skills-backup");

const CORE = new Set([
  "computer-use", "browser-cdp", "ui-ux-pro-max", "graphify", "markdown-diagrams",
  "write-a-skill", "find-skills", "reverse-engineer-anything",
]);

const args = new Set(process.argv.slice(2));
const DRY = args.has("--dry-run");
const RESTORE = args.has("--restore");

function walk(dir, out = []) {
  let entries;
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return out; }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, out);
    else if (entry.isFile() && entry.name === "SKILL.md") out.push(full);
  }
  return out;
}

function readFrontmatter(text) {
  const match = /^\uFEFF?---\r?\n([\s\S]*?)\r?\n---\r?\n/.exec(text);
  if (!match) return null;
  const fields = {};
  for (const line of match[1].split(/\r?\n/)) {
    const m = /^([A-Za-z0-9_-]+)\s*:\s*(.*)$/.exec(line);
    if (!m) continue;
    fields[m[1]] = m[2].replace(/^["\x27]|["\x27]$/g, "").trim();
  }
  return { match, body: match[1], fields };
}

function setHidden(text, hidden) {
  const fm = readFrontmatter(text);
  if (!fm) return { text, changed: false };
  const has = new RegExp("^" + MARK + "\\s*:", "m").test(fm.body);
  if (hidden && has) return { text, changed: false };
  if (!hidden && !has) return { text, changed: false };
  const lines = fm.body.split(/\r?\n/).filter((line) => !new RegExp("^" + MARK + "\\s*:").test(line));
  if (hidden) lines.push(MARK + ": true");
  const rebuilt = text.slice(0, fm.match.index) + "---\n" + lines.join("\n") + "\n---\n" + text.slice(fm.match.index + fm.match[0].length);
  return { text: rebuilt, changed: true };
}

function categoryOf(name) {
  const n = name.toLowerCase();
  if (/^\d{2}-/.test(n)) return "пентест";
  if (n.startsWith("cc-")) return "ECC / инженерия";
  if (n.startsWith("craft-")) return "ArtCraft";
  if (n.startsWith("replica-")) return "клоны приложений";
  if (/(browser|computer|agent-reach|agentation|ai-meeting)/.test(n)) return "агент / браузер / компьютер";
  if (/(design|ui-ux|imagegen|brandkit|minimalist|industrial|gpt-taste|emil-|impeccable|stitch|html-reference|redesign)/.test(n)) return "дизайн";
  if (/(ecu|inpa|tunerpro|xdf|a2l)/.test(n)) return "ЭБУ / прошивки";
  if (/^office/.test(n)) return "офисные файлы";
  if (/(reverse|ghidra|ida|binary|frida)/.test(n)) return "реверс / бинарники";
  if (/(codebase|graphify|tdd|review|refactor|diagnos|bug|test|git|pre-commit|skills)/.test(n)) return "код / процесс";
  if (/(tor|darknet|onion|pentest|osint|breach)/.test(n)) return "безопасность / OSINT";
  return "прочее";
}

const files = DIRS.flatMap((dir) => walk(dir));
const records = [];
let changed = 0;

for (const file of files) {
  let text;
  try { text = fs.readFileSync(file, "utf8"); } catch { continue; }
  const fm = readFrontmatter(text);
  if (!fm) continue;
  const name = (fm.fields.name || path.basename(path.dirname(file))).trim();
  const description = (fm.fields.description || "").replace(/\s+/g, " ").trim();
  const isCore = CORE.has(name);
  records.push({ file, name, description, isCore });
  const result = setHidden(text, RESTORE ? false : !isCore);
  if (result.changed) {
    changed += 1;
    if (!DRY) {
      if (!RESTORE) {
        fs.mkdirSync(BACKUP_DIR, { recursive: true });
        const slug = path.relative(HOME, file).replace(/[\\/:]/g, "_");
        const backupFile = path.join(BACKUP_DIR, slug);
        if (!fs.existsSync(backupFile)) fs.writeFileSync(backupFile, text, "utf8");
      }
      fs.writeFileSync(file, result.text, "utf8");
    }
  }
}

const seen = new Set();
const indexLines = [
  "# Индекс специализированных навыков",
  "",
  "Базовые навыки уже в контексте. Здесь — остальные: прочитай нужный SKILL.md по пути",
  "или попроси пользователя вызвать /skill:<имя>.",
  "",
];
const byCategory = new Map();
for (const record of records) {
  if (record.isCore) continue;
  if (seen.has(record.name)) continue;
  seen.add(record.name);
  const category = categoryOf(record.name);
  if (!byCategory.has(category)) byCategory.set(category, []);
  const short = record.description.length > 120 ? record.description.slice(0, 117) + "..." : record.description;
  byCategory.get(category).push("- **" + record.name + "** — " + (short || "без описания") + "\n  путь: " + record.file);
}
for (const [category, lines] of [...byCategory.entries()].sort((a, b) => a[0].localeCompare(b[0], "ru"))) {
  indexLines.push("## " + category, "", ...lines, "");
}

if (RESTORE) {
  if (!DRY && fs.existsSync(INDEX_FILE)) fs.unlinkSync(INDEX_FILE);
  console.log((DRY ? "[dry-run] " : "") + "снята метка с файлов: " + changed + "; индекс " + (DRY ? "не тронут" : "удалён"));
} else {
  const text = indexLines.join("\n");
  if (!DRY) fs.writeFileSync(INDEX_FILE, text, "utf8");
  const core = records.filter((r) => r.isCore).map((r) => r.name);
  console.log((DRY ? "[dry-run] " : "") + "навыков найдено: " + records.length + ", изменено файлов: " + changed);
  console.log("базовые (в контексте): " + core.join(", "));
  console.log("индекс: " + INDEX_FILE + " (" + text.length + " символов, " + seen.size + " навыков)");
}