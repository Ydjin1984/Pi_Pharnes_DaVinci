// Проверка целостности установленного пакета pi.
//
// Зачем: установка и обновление pi пишут пакет пофайлово (npm ci / npm install).
// Если в этот момент запустить pi (или если установка оборвалась), бандл
// ссылается на ещё не записанный чанк и падает:
//
//   Error: MCP failed to load: Cannot find module
//   '.../dist/bundle/chunks/runtime-XXXX.js' imported from '.../chunk-YYYY.js'
//
// Скрипт проверяет, что все относительные import / import() внутри chunks
// указывают на существующие файлы.
//
// Важно: проверять надо АКТИВНЫЙ экземпляр pi. С версии 1.9 официальный
// установщик кладёт pi в ~/.pi/agent/install/releases/<версия> (управляемая
// установка), а не в глобальный npm. Какой экземпляр активен, решает
// pi-layout.mjs — иначе проверка смотрела бы в пустой npm-каталог и ругалась
// «пакет не найден» на здоровой установке.
//
// Использование:
//   node check-integrity.mjs                                    # проверка
//   node check-integrity.mjs --quiet                            # без строки OK
//   node check-integrity.mjs --package-dir <каталог пакета>     # явно указать пакет
//
// Код возврата: 0 — цел, 1 — битый, 2 — пакет не найден.

import fs from "node:fs";
import path from "node:path";

import { describeLayout, detectLayout } from "./pi-layout.mjs";

const quiet = process.argv.includes("--quiet");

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
  if (explicit) return { pkgDir: path.resolve(explicit), layout: null };
  const layout = detectLayout();
  if (layout.kind === "none") return { pkgDir: "", layout };
  return { pkgDir: layout.pkgDir, layout };
}

const { pkgDir, layout } = resolvePackageDir();
if (!pkgDir) {
  console.error("   !   пакет pi не найден: установите официальный pi (см. README)");
  process.exit(2);
}

const chunks = path.join(pkgDir, "dist", "bundle", "chunks");
if (!fs.existsSync(chunks)) {
  console.error("   !   пакет pi не найден: " + pkgDir + " (нет dist/bundle/chunks)");
  console.error("       Похоже, установлен старый pi (0.7x) или нестандартная сборка.");
  console.error("       Нужен pi 1.9+ на Node 22.19+: обновите Node и поставьте официальный pi.");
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
  console.error("   !   пакет pi установлен не полностью — нет файлов: " + [...missing].join(", "));
  process.exit(1);
}

if (!quiet) {
  const where = layout ? describeLayout(layout) : pkgDir;
  console.log("   OK  пакет pi цел: " + files.length + " чанков, все импорты разрешаются");
  console.log("       " + where);
}
process.exit(0);
