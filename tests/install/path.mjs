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

check("install.sh: есть ensure_pi_shim и ensure_profile_path", () => {
  indexOfOrFail(sh, "ensure_pi_shim()", "функция ensure_pi_shim");
  indexOfOrFail(sh, "ensure_profile_path()", "функция ensure_profile_path");
});

check("install.sh: шим создаётся в каталоге, который уже в PATH", () => {
  const start = indexOfOrFail(sh, "ensure_pi_shim()");
  const body = sh.slice(start, sh.indexOf("ensure_profile_path()", start));
  if (!body.includes('case ":$PATH:"')) throw new Error("не проверяется PATH");
  if (!body.includes("write_pi_shim")) throw new Error("не вызывается write_pi_shim");
  if (!body.includes("/usr/local/bin")) throw new Error("нет запасного каталога /usr/local/bin (root)");
});

check("install.sh: шим сам подставляет Node из ~/.local/node", () => {
  const start = indexOfOrFail(sh, "write_pi_shim()");
  const body = sh.slice(start, sh.indexOf("ensure_pi_shim()", start));
  if (!body.includes(".local/node/bin")) throw new Error("шим не добавляет ~/.local/node/bin в PATH");
  if (!body.includes("exec ")) throw new Error("шим не запускает настоящий pi через exec");
});

check("install.sh: шим и профиль вызываются до проверки на шаге 9", () => {
  const call = indexOfOrFail(sh, 'PI_SHIM="$(ensure_pi_shim)"', "вызов ensure_pi_shim");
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

check("install.sh: Node ставится автоматически с nodejs.org", () => {
  indexOfOrFail(sh, "install_node_lts()", "функция install_node_lts");
  indexOfOrFail(sh, "nodejs.org/dist/latest-v22.x", "источник Node — nodejs.org");
  indexOfOrFail(sh, "verify_node_download", "проверка контрольной суммы Node");
  indexOfOrFail(sh, "ensure_node", "вызов ensure_node");
  indexOfOrFail(sh, "node_profile_path", "запись PATH к Node в профиль");
  indexOfOrFail(sh, "--no-node", "флаг отказа от автоустановки Node");
});

check("install.sh: блок pi-node-functions помечен для живого теста", () => {
  indexOfOrFail(sh, "# >>> pi-node-functions >>>", "начало маркера Node");
  indexOfOrFail(sh, "# <<< pi-node-functions <<<", "конец маркера Node");
  if (!fs.existsSync(path.join(ROOT, "tests", "install", "node-linux.sh"))) {
    throw new Error("нет tests/install/node-linux.sh");
  }
});

check("install.ps1: Node ставится автоматически с nodejs.org", () => {
  indexOfOrFail(ps1, "function Install-NodeRuntime", "функция Install-NodeRuntime");
  indexOfOrFail(ps1, "nodejs.org/dist/latest-v22.x", "источник Node — nodejs.org");
  indexOfOrFail(ps1, "Get-FileHash", "проверка контрольной суммы Node");
  indexOfOrFail(ps1, "function Add-NodeDirToPath", "добавление Node в PATH");
  const call = indexOfOrFail(ps1, "Install-NodeRuntime", "вызов");
  const step2 = indexOfOrFail(ps1, "Write-Step 2 'Официальный pi'", "шаг 2");
  if (call > step2) throw new Error("автоустановка Node идёт после установки pi");
});

check("install.ps1: шим подставляет Node из %LOCALAPPDATA%\\pi\\node", () => {
  if (!ps1.includes("%LOCALAPPDATA%\\pi\\node\\node.exe")) {
    throw new Error("шим не подставляет Node в PATH");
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
