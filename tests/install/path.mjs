#!/usr/bin/env node
/**
 * tests/install/path.mjs — сторож установки: команда pi должна работать СРАЗУ.
 *
 * Историю бага видно в CHANGELOG за 2.8.2: установщик правил PATH пользователя
 * (реестр / профиль) и PATH своего процесса, но уже открытое окно этого не
 * видит — Windows не возвращает окружение родителю, а «curl | bash» вообще
 * подоболочка. Поэтому оба установщика кладут шим в каталог, который в PATH
 * УЖЕ есть. Тест следит, чтобы эту логику не выкинули при следующей правке.
 *
 * Запуск: node tests/install/path.mjs
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, "..", "..");

let passed = 0;
const failures = [];

function check(name, fn) {
  try {
    fn();
    passed += 1;
    console.log("  OK   " + name);
  } catch (error) {
    failures.push({ name, error });
    console.log("  FAIL " + name + " — " + error.message);
  }
}

function read(rel) {
  return fs.readFileSync(path.join(ROOT, rel), "utf8");
}

function indexOfOrFail(haystack, needle, what) {
  const at = haystack.indexOf(needle);
  if (at < 0) throw new Error("не найдено: " + (what || needle));
  return at;
}

const ps1 = read("install.ps1");
const sh = read("install.sh");
const readme = read("README.md");

// --- Windows ---------------------------------------------------------------

check("install.ps1: есть Install-PiShim и маркер шима", () => {
  indexOfOrFail(ps1, "function Install-PiShim", "функция Install-PiShim");
  indexOfOrFail(ps1, "$script:PiShimMarker", "маркер шима");
});

check("install.ps1: Install-PiShim вызывается после Assert-PiBinInUserPath", () => {
  const afterPath = indexOfOrFail(ps1, "Assert-PiBinInUserPath", "Assert-PiBinInUserPath");
  // ищем вызов именно функции, а не её объявление (объявление идёт раньше)
  const call = ps1.indexOf("$piShim = Install-PiShim");
  if (call < 0) throw new Error("нет вызова $piShim = Install-PiShim");
  if (call < afterPath) throw new Error("шим ставится раньше записи PATH пользователя");
});

check("install.ps1: шим кладётся в каталог, который уже в PATH", () => {
  const fn = ps1.slice(indexOfOrFail(ps1, "function Get-PiShimDir"));
  const body = fn.slice(0, fn.indexOf("\nfunction Install-PiShim"));
  if (!body.includes("$env:Path")) throw new Error("get-pishimdir не проверяет $env:Path");
  if (!body.includes("Test-Path")) throw new Error("get-pishimdir не проверяет существование каталога");
});

check("install.ps1: тело pi.cmd — только ASCII (OEM-кодировка консоли)", () => {
  const start = indexOfOrFail(ps1, "$body = @(");
  const end = ps1.indexOf(") -join", start);
  if (end < 0) throw new Error("не найден конец блока $body");
  const body = ps1.slice(start, end);
  for (const ch of body) {
    if (ch.charCodeAt(0) > 127) throw new Error("не-ASCII символ в pi.cmd: " + JSON.stringify(ch));
  }
});

check("install.ps1: есть подсказка для текущего окна вместо «новый терминал»", () => {
  indexOfOrFail(ps1, "function Get-PiCurrentWindowHint", "Get-PiCurrentWindowHint");
  indexOfOrFail(ps1, "Get-PiCurrentWindowHint", "вызов подсказки");
});

// --- POSIX -----------------------------------------------------------------

check("install.sh: есть ensure_pi_symlink и ensure_profile_path", () => {
  indexOfOrFail(sh, "ensure_pi_symlink()", "функция ensure_pi_symlink");
  indexOfOrFail(sh, "ensure_profile_path()", "функция ensure_profile_path");
});

check("install.sh: симлинк создаётся в каталоге, который уже в PATH", () => {
  const start = indexOfOrFail(sh, "ensure_pi_symlink()");
  const body = sh.slice(start, sh.indexOf("ensure_profile_path()", start));
  if (!body.includes('case ":$PATH:"')) throw new Error("не проверяется PATH");
  if (!body.includes("ln -s")) throw new Error("не создаётся симлинк");
});

check("install.sh: симлинк и профиль вызываются до проверки на шаге 9", () => {
  const call = indexOfOrFail(sh, 'PI_SHIM="$(ensure_pi_symlink)"', "вызов ensure_pi_symlink");
  const step9 = indexOfOrFail(sh, 'step 9 "Проверка"', "шаг 9");
  if (call > step9) throw new Error("шим ставится после проверки — в отчёте он не увиден");
});

check("install.sh: строка PATH пишется в профиль", () => {
  indexOfOrFail(sh, ".pi/agent/bin", "строка PATH в профиле");
  if (!sh.includes("~/.bashrc") && !sh.includes('$HOME/.bashrc')) {
    throw new Error("профиль .bashrc не упоминается");
  }
});

// --- Документация ----------------------------------------------------------

check("install.sh: маркеры pi-path-functions на месте (их читает живой тест)", () => {
  indexOfOrFail(sh, "# >>> pi-path-functions >>>", "начало маркера");
  indexOfOrFail(sh, "# <<< pi-path-functions <<<", "конец маркера");
});

check("tests/install/path-linux.sh: живой тест на месте", () => {
  if (!fs.existsSync(path.join(ROOT, "tests", "install", "path-linux.sh"))) {
    throw new Error("нет tests/install/path-linux.sh");
  }
});

check("README: Windows ставится командой, работающей в текущем окне", () => {
  if (!/irm https:\/\/raw\.githubusercontent\.com\/[^\s]+\/install\.ps1 \| iex/.test(readme)) {
    throw new Error("в README нет «irm … | iex» для Windows");
  }
});

check("README: объяснено, почему pi работает сразу", () => {
  if (!/работает сразу/i.test(readme)) throw new Error("нет раздела про работу pi сразу после установки");
});

// --- Итог ------------------------------------------------------------------

console.log("");
if (failures.length > 0) {
  console.log("  Провалено: " + failures.length + " из " + (passed + failures.length));
  process.exit(1);
}
console.log("  Все проверки пройдены: " + passed);
process.exit(0);
