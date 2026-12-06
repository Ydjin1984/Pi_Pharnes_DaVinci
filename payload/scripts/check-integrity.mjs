// Проверка целостности установленного пакета pi.
//
// Зачем: `npm install -g @earendil-works/pi-coding-agent` идёт минутами и
// перезаписывает dist/bundle/chunks пофайлово. Если в этот момент запустить pi
// (или если npm оборвался), бандл ссылается на ещё не записанный чанк и падает:
//
//   Error: MCP failed to load: Cannot find module
//   '.../dist/bundle/chunks/runtime-XXXX.js' imported from '.../chunk-YYYY.js'
//
// Скрипт проверяет, что все относительные import / import() внутри chunks
// указывают на существующие файлы.
//
// Использование:
//   node check-integrity.mjs           # проверка, код 0 = цел, 1 = битый, 2 = пакет не найден
//   node check-integrity.mjs --quiet   # без строки OK

import fs from "node:fs";
import path from "node:path";
import { spawnSync } from "node:child_process";

const PKG = "@earendil-works/pi-coding-agent";
const quiet = process.argv.includes("--quiet");

function npmGlobalRoot() {
  const npm = process.platform === "win32" ? "npm.cmd" : "npm";
  const run = spawnSync(npm, ["root", "-g"], { encoding: "utf8", windowsHide: true });
  if (run.status === 0 && run.stdout && run.stdout.trim()) return run.stdout.trim();
  if (process.env.APPDATA) return path.join(process.env.APPDATA, "npm", "node_modules");
  return path.join(process.env.HOME || process.env.USERPROFILE || "", ".npm-global", "lib", "node_modules");
}

const root = process.env.PI_NPM_ROOT || npmGlobalRoot();
const pkgDir = path.join(root, ...PKG.split("/"));
const chunks = path.join(pkgDir, "dist", "bundle", "chunks");

if (!fs.existsSync(chunks)) {
  console.error("   ! пакет pi не найден: " + pkgDir);
  process.exit(2);
}

const files = fs.readdirSync(chunks).filter((f) => f.endsWith(".js"));
const have = new Set(files);
const re = /import\(\s*["'](\.\/[^"']+)["']\s*\)|from\s*["'](\.\/[^"']+)["']/g;
const missing = new Set();

for (const f of files) {
  let text;
  try {
    text = fs.readFileSync(path.join(chunks, f), "utf8");
  } catch {
    missing.add(f + " (не читается)");
    continue;
  }
  let m;
  while ((m = re.exec(text))) {
    const spec = (m[1] || m[2]).replace("./", "");
    if (!have.has(spec)) missing.add(spec);
  }
}

if (missing.size > 0) {
  console.error("   ! пакет pi установлен не полностью — нет файлов: " + [...missing].join(", "));
  process.exit(1);
}

if (!quiet) console.log("   OK  пакет pi цел: " + files.length + " чанков, все импорты разрешаются");
process.exit(0);
