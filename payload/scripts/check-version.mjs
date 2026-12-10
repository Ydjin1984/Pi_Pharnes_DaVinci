#!/usr/bin/env node
/**
 * check-version.mjs — сторож версии сборки.
 *
 * Смысл: у пользователей нет другого способа узнать, что сборка устарела,
 * кроме числа в VERSION. Поэтому если изменились payload/ или установщики,
 * а версия осталась прежней — это ошибка, и скрипт её ловит.
 *
 * Что проверяет:
 *   1. VERSION существует и выглядит как семантическая версия;
 *   2. если в рабочей копии есть изменения в payload/ или install.*,
 *      то VERSION отличается от версии в последнем коммите;
 *   3. в CHANGELOG.md есть раздел для текущей версии.
 *
 * Использование:
 *   node payload/scripts/check-version.mjs          # проверить
 *   node payload/scripts/check-version.mjs --quiet  # только ошибки
 *
 * Код возврата: 0 — всё в порядке, 1 — нарушение.
 */

import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, '..', '..');
const quiet = process.argv.includes('--quiet');

const problems = [];
const notes = [];

function log(text) {
  if (!quiet) console.log(text);
}

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch {
    return null;
  }
}

function git(args) {
  try {
    return execFileSync('git', args, { cwd: ROOT, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch {
    return null;
  }
}

// --- 1. Версия --------------------------------------------------------------

const versionRaw = readText(path.join(ROOT, 'VERSION'));
if (versionRaw === null) {
  problems.push('нет файла VERSION в корне репозитория');
}

const version = (versionRaw || '').trim();
if (version && !/^\d+\.\d+\.\d+$/.test(version)) {
  problems.push('VERSION должен быть в виде «2.1.0», сейчас: «' + version + '»');
}
log('Версия сборки: ' + (version || '(нет)'));

// --- 2. Изменившиеся файлы --------------------------------------------------

const status = git(['status', '--porcelain']);
if (status === null) {
  notes.push('git недоступен — проверка «версия повышена вместе с изменением» пропущена');
} else {
  const touched = [];
  for (const line of status.split('\n')) {
    if (!line.trim()) continue;
    let file = line.slice(3).trim();
    // переименование выглядит как «old -> new»
    const arrow = file.indexOf(' -> ');
    if (arrow >= 0) file = file.slice(arrow + 4).trim();
    file = file.replace(/^"|"$/g, '');
    touched.push(file);
  }

  const relevant = touched.filter((f) => f.startsWith('payload/') || /^install\.(ps1|sh)$/.test(f));
  log('Изменено файлов, влияющих на сборку: ' + relevant.length);

  if (relevant.length > 0) {
    const prevRaw = git(['show', 'HEAD:VERSION']);
    const prev = prevRaw === null ? '' : prevRaw.trim();

    if (prev === '') {
      notes.push('VERSION появился впервые — повышать не с чего');
    } else if (prev === version) {
      problems.push(
        'версия не повышена: ' + version + ' была и в прошлом коммите, ' +
        'но изменилось ' + relevant.length + ' файл(ов): ' + relevant.slice(0, 5).join(', ') +
        (relevant.length > 5 ? ' …' : '') +
        '. Повысьте VERSION и допишите CHANGELOG.md.'
      );
    } else {
      log('Версия повышена: ' + prev + ' -> ' + version);
    }
  } else {
    log('Файлы сборки не изменены — повышение версии не требуется');
  }
}

// --- 3. CHANGELOG -----------------------------------------------------------

const changelog = readText(path.join(ROOT, 'CHANGELOG.md'));
if (changelog === null) {
  problems.push('нет файла CHANGELOG.md');
} else if (version && !changelog.includes('## ' + version)) {
  problems.push('в CHANGELOG.md нет раздела «## ' + version + '»');
}

// --- 4. BOM в PowerShell-файлах ---------------------------------------------
// Windows PowerShell 5.1 читает .ps1 без BOM в системной кодировке: кириллица
// превращается в мусор, а часть последовательностей — в «умные кавычки», из-за
// которых скрипт вообще не разбирается (Unexpected token). Поэтому все наши
// .ps1 обязаны начинаться с UTF-8 BOM.

function ps1Files(dir) {
  const out = [];
  const walk = (d) => {
    let entries;
    try {
      entries = fs.readdirSync(d, { withFileTypes: true });
    } catch {
      return;
    }
    for (const e of entries) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else if (e.name.toLowerCase().endsWith('.ps1')) out.push(p);
    }
  };
  walk(dir);
  return out;
}

const scripts = [path.join(ROOT, 'install.ps1'), ...ps1Files(path.join(ROOT, 'payload'))];
for (const file of scripts) {
  let buf;
  try {
    buf = fs.readFileSync(file);
  } catch {
    continue;
  }
  const hasBom = buf.length >= 3 && buf[0] === 0xef && buf[1] === 0xbb && buf[2] === 0xbf;
  if (!hasBom) {
    problems.push(
      'нет UTF-8 BOM: ' + path.relative(ROOT, file) +
        ' — Windows PowerShell 5.1 прочитает файл в системной кодировке и сломает кириллицу',
    );
  }
}

// --- Итог -------------------------------------------------------------------

for (const note of notes) console.log('   !  ' + note);

if (problems.length > 0) {
  console.error('');
  for (const p of problems) console.error('   ОШИБКА  ' + p);
  console.error('');
  console.error('Правила: CONTRIBUTING.md');
  process.exit(1);
}

if (!quiet) {
  console.log('');
  console.log('  Версия в порядке.');
}
process.exit(0);
