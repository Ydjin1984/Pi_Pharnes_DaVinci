// computer-use: управление компьютером для pi через UI Automation.
//
// Работает как надстройка над win-uia.ps1 — долгоживущим процессом PowerShell,
// который держит дерево доступности между шагами. Здесь только: протокол,
// разрешения, проверка результата и человеческий текст для модели.
//
// Главный принцип: сначала элементы интерфейса, и только если их не видно —
// снимок экрана. Мышь и координаты — последний довод, а не первый.

import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const AGENT_DIR = path.join(os.homedir(), '.pi', 'agent');
const ENGINE = process.env.PI_UIA_ENGINE || path.join(AGENT_DIR, 'scripts', 'win-uia.ps1');
const LOG_DIR = path.join(AGENT_DIR, 'logs');
const REVOKE_FLAG = path.join(AGENT_DIR, 'computer-use.revoked');

// --- процесс движка ---------------------------------------------------------

let child = null;
let seq = 0;
let buffer = '';
const pending = new Map();

function logFile() {
  const d = new Date();
  const stamp = d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
  return path.join(LOG_DIR, 'computer-use-' + stamp + '.jsonl');
}

function startEngine() {
  if (child) return child;
  if (!fs.existsSync(ENGINE)) {
    throw new Error('движок не найден: ' + ENGINE + '. Переустановите сборку: pi update --force');
  }
  try { fs.mkdirSync(LOG_DIR, { recursive: true }); } catch { }

  const exe = process.env.PI_UIA_POWERSHELL || 'powershell.exe';
  const args = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ENGINE];
  try { args.push('-LogPath', logFile()); } catch { }

  child = spawn(exe, args, { windowsHide: true, stdio: ['pipe', 'pipe', 'pipe'] });
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');

  child.stdout.on('data', (chunk) => {
    buffer += chunk;
    let idx;
    while ((idx = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, idx).trim();
      buffer = buffer.slice(idx + 1);
      if (!line) continue;
      let msg;
      try { msg = JSON.parse(line); } catch { continue; }
      const slot = pending.get(msg.id);
      if (!slot) continue;
      pending.delete(msg.id);
      clearTimeout(slot.timer);
      if (msg.ok) slot.resolve(msg.result);
      else slot.reject(new Error((msg.error && msg.error.code ? msg.error.code + '|' : '') + (msg.error ? msg.error.message : 'неизвестная ошибка')));
    }
  });

  const die = (why) => {
    const dead = child;
    child = null;
    buffer = '';
    for (const [, slot] of pending) {
      clearTimeout(slot.timer);
      slot.reject(new Error('MOVED|движок остановлен: ' + why));
    }
    pending.clear();
    if (dead && !dead.killed) { try { dead.kill(); } catch { } }
  };

  child.stderr.on('data', () => { });
  child.on('exit', (code) => die('код выхода ' + code));
  child.on('error', (e) => die(e.message));

  return child;
}

function stopEngine() {
  if (!child) return;
  const dead = child;
  child = null;
  buffer = '';
  try { dead.stdin.end(); } catch { }
  try { dead.kill(); } catch { }
  for (const [, slot] of pending) { clearTimeout(slot.timer); slot.reject(new Error('MOVED|движок остановлен')); }
  pending.clear();
}

function call(op, params, timeoutMs) {
  startEngine();
  const id = ++seq;
  const req = Object.assign({ id: id, op: op }, params || {});
  const limit = timeoutMs || 20000;

  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      // Зависший вызов UI Automation лечится только перезапуском движка:
      // приложение могло заблокировать свой поток интерфейса.
      stopEngine();
      reject(new Error('TIMEOUT|окно не ответило за ' + limit + ' мс'));
    }, limit);

    pending.set(id, { resolve: resolve, reject: reject, timer: timer });
    try {
      child.stdin.write(JSON.stringify(req) + '\n');
    } catch (e) {
      clearTimeout(timer);
      pending.delete(id);
      reject(new Error('MOVED|не удалось отправить запрос: ' + e.message));
    }
  });
}

// --- разрешения и перехват --------------------------------------------------

let consented = false;
let hotkeyProc = null;

function revokeActive() {
  try { return fs.existsSync(REVOKE_FLAG); } catch { return false; }
}

function startPanicHotkey() {
  if (hotkeyProc) return;
  const helper = path.join(AGENT_DIR, 'scripts', 'win-uia-hotkey.ps1');
  if (!fs.existsSync(helper)) return;
  try {
    hotkeyProc = spawn(process.env.PI_UIA_POWERSHELL || 'powershell.exe',
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', helper, '-FlagPath', REVOKE_FLAG],
      { windowsHide: true, stdio: 'ignore', detached: false });
    hotkeyProc.on('exit', () => { hotkeyProc = null; });
  } catch { hotkeyProc = null; }
}

function clearRevoke() {
  try { if (fs.existsSync(REVOKE_FLAG)) fs.unlinkSync(REVOKE_FLAG); } catch { }
}

async function ensureConsent(ctx, action) {
  if (revokeActive()) {
    throw new Error('USER_TAKEOVER|вы забрали управление. Не повторяйте действия — спросите пользователя, продолжать ли, а он вернёт управление командой /computer allow');
  }
  if (consented) return;
  if (process.env.PI_COMPUTER_ALLOW === '1') { consented = true; startPanicHotkey(); return; }
  if (!ctx || !ctx.hasUI) {
    throw new Error('NO_CONSENT|управление компьютером не разрешено в неинтерактивном режиме. Запустите pi в терминале и разрешите доступ, либо задайте переменную PI_COMPUTER_ALLOW=1');
  }
  const ok = await ctx.ui.confirm(
    'Управление компьютером',
    'Агент просит разрешение действовать на компьютере: ' + action + '.\n\n' +
    'Он будет видеть открытые окна и их элементы, нажимать кнопки, вводить текст и запускать программы.\n' +
    'Остановить в любой момент: Ctrl+Alt+Shift+Backspace или команда /computer revoke.\n\n' +
    'Разрешить до конца сессии?'
  );
  if (!ok) throw new Error('DENIED|пользователь не разрешил управление компьютером');
  consented = true;
  clearRevoke();
  startPanicHotkey();
}

// --- кэш снимков для сравнения ---------------------------------------------

const lastSnapshots = new Map();

function remember(windowKey, text) {
  lastSnapshots.set(windowKey, { text: text, at: Date.now() });
}

// Идентификаторы e1, e2… пересчитываются на каждом снимке, поэтому сравнивать
// строки вместе с ними нельзя — иначе «изменилось всё». Убираем префикс eNN
// и сравниваем только содержимое: тип, название, состояние.
function normalizeLine(line) {
  return line.replace(/^(\s*)e\d+\s+/, '$1');
}

function diffAgainst(windowKey, text) {
  const prev = lastSnapshots.get(windowKey);
  if (!prev) return null;
  const before = new Set(prev.text.split('\n').map((s) => normalizeLine(s).trim()).filter(Boolean));
  const after = text.split('\n').map((s) => normalizeLine(s).trim()).filter(Boolean);
  const afterSet = new Set(after);
  const added = after.filter((s) => !before.has(s));
  const removed = [...before].filter((s) => !afterSet.has(s));
  if (added.length === 0 && removed.length === 0) return { added: [], removed: [] };
  return { added: added, removed: removed };
}

const MAX_DIFF_LINES = 8;

function renderDiff(d) {
  if (!d) return '';
  if (d.added.length === 0 && d.removed.length === 0) return '\nизменений нет';
  const parts = [];
  if (d.added.length) {
    const shown = d.added.slice(0, MAX_DIFF_LINES);
    parts.push('появилось (' + d.added.length + '):\n' + shown.map((s) => '  + ' + s).join('\n') + (d.added.length > shown.length ? '\n  …' : ''));
  }
  if (d.removed.length) {
    const shown = d.removed.slice(0, MAX_DIFF_LINES);
    parts.push('исчезло (' + d.removed.length + '):\n' + shown.map((s) => '  - ' + s).join('\n') + (d.removed.length > shown.length ? '\n  …' : ''));
  }
  return '\n' + parts.join('\n');
}

// Автопроверка после действия: снимаем состояние и показываем модели, что изменилось.
// Один лишний снимок (~100 мс) экономит целый круг «а сработало ли».
async function verifyAfter(window, baselineKey) {
  let snap;
  try { snap = await call('snapshot', { window: window, max_nodes: 200 }, 8000); } catch { return ''; }
  const d = diffAgainst(baselineKey || snap.window.id, snap.text);
  remember(snap.window.id, snap.text);
  return renderDiff(d);
}

// --- вспомогательное оформление ---------------------------------------------

const READ_ONLY = new Set(['windows', 'snapshot', 'read', 'find', 'screenshot', 'focus', 'wait', 'state', 'ping']);
const ACTION_NAMES = {
  windows: 'просмотр окон',
  snapshot: 'просмотр элементов окна',
  read: 'чтение текста окна',
  find: 'поиск элемента',
  screenshot: 'снимок экрана',
  focus: 'переключение на окно',
  wait: 'ожидание',
  click: 'нажатие',
  type: 'ввод текста',
  key: 'нажатие клавиш',
  scroll: 'прокрутка',
  app: 'запуск или закрытие программы',
  do: 'цепочка действий',
  state: 'проверка состояния'
};

function header(r) {
  const bits = [];
  if (r.window) bits.push((r.window.id || '') + ' «' + (r.window.title || '') + '»');
  if (r.mode) {
    const how = r.mode === 'points' ? 'сеткой точек' : (r.mode === 'ocr' ? 'распознаванием текста' : 'деревом элементов');
    bits.push('обход: ' + how);
  }
  if (typeof r.shown === 'number' && typeof r.nodes === 'number') bits.push('показано ' + r.shown + ' из ' + r.nodes);
  if (r.truncated) bits.push('обрезано');
  return bits.join(' · ');
}

function text(t) {
  return { type: 'text', text: t };
}

// --- расширение -------------------------------------------------------------

export default function (pi) {
  // --- просмотр ---

  pi.registerTool({
    name: 'computer_windows',
    label: 'computer_windows',
    description: 'Список открытых окон на этом компьютере: идентификатор (w1, w2…), заголовок, программа, размер, состояние. Начинайте работу с компьютера этим инструментом, если не знаете, какое окно нужно.',
    parameters: { type: 'object', properties: {}, required: [] },
    execute: async function () {
      const r = await call('windows', {}, 15000);
      return { content: [text('Открыто окон: ' + r.count + '\n\n' + r.text)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_snapshot',
    label: 'computer_snapshot',
    description:
      'Показать интерактивные элементы окна: кнопки, поля, списки, меню, вкладки. Каждый элемент получает идентификатор e1, e2… — по нему потом нажимайте и вводите текст. Это основной способ «увидеть» программу: он точнее и дешевле скриншота.\n' +
      'Если after_action=true, в ответе будет только то, что изменилось после прошлого снимка этого окна.\n' +
      'Если mode=points — у окна пустое дерево доступности, элементы найдены опросом точек; всё работает, но после перерисовки лучше сделать снимок заново.\n' +
      'Если mode=ocr — интерфейс не отдаёт элементы вообще: текст распознан с картинки и возвращён словами t1, t2… По ним можно нажимать.\n' +
      'Если hollow=true — не видно даже текста: переходите на computer_screenshot с annotate=true.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно: w1 из computer_windows, часть заголовка или имя программы (notepad, chrome). Пусто — активное окно.' },
        max_nodes: { type: 'integer', description: 'Сколько элементов вернуть (по умолчанию 150).', minimum: 10, maximum: 1200 },
        interactive_only: { type: 'boolean', description: 'Только элементы, с которыми можно взаимодействовать (по умолчанию true). false — весь текст и контейнеры.' },
        after_action: { type: 'boolean', description: 'Вернуть только изменения относительно прошлого снимка этого окна.' }
      },
      required: []
    },
    execute: async function (toolCallId, params) {
      const req = { window: params.window, max_nodes: params.max_nodes, interactive_only: params.interactive_only };
      const r = await call('snapshot', req, 25000);
      const key = r.window.id;
      const d = params.after_action ? diffAgainst(key, r.text) : null;
      remember(key, r.text);

      let body;
      if (params.after_action) {
        body = r.text + renderDiff(d);
      } else {
        body = r.text || '(пусто)';
      }
      const head = header(r);
      const ocrPart = r.ocr_text ? '\n\nРаспознанный текст:\n' + r.ocr_text : '';
      const hint = r.hint ? '\n\n' + r.hint : '';
      return { content: [text(head + '\n\n' + body + ocrPart + hint)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_read',
    label: 'computer_read',
    description: 'Прочитать текст окна, ничего не нажимая: значения полей, подписи, элементы списков, содержимое таблиц и редакторов. Дешевле снимка элементов, когда нужно именно содержимое.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно: w1, часть заголовка или имя программы. Пусто — активное.' },
        max_nodes: { type: 'integer', description: 'Максимум строк (по умолчанию 200).', minimum: 1, maximum: 800 }
      },
      required: []
    },
    execute: async function (toolCallId, params) {
      const r = await call('read', { window: params.window, max_nodes: params.max_nodes }, 25000);
      const head = 'окно «' + r.window.title + '» · строк: ' + r.count;
      return { content: [text(head + '\n\n' + (r.text || '(текста нет)'))], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_find',
    label: 'computer_find',
    description: 'Найти элементы окна по части названия или AutomationId. Возвращает идентификаторы e1, e2… готовые для computer_click. Дешевле полного снимка, когда известно, что искать.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно: w1, часть заголовка или имя программы.' },
        text: { type: 'string', description: 'Часть названия элемента или AutomationId, без учёта регистра.' }
      },
      required: ['text']
    },
    execute: async function (toolCallId, params) {
      const r = await call('find', { window: params.window, text: params.text }, 25000);
      if (r.count === 0) {
        return { content: [text('Не найдено: "' + params.text + '". Сделайте computer_snapshot или computer_screenshot annotate=true.')], details: r };
      }
      return { content: [text('Найдено: ' + r.count + '\n\n' + r.text)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_ocr',
    label: 'computer_ocr',
    description:
      'Распознать текст на окне с картинки и получить слова как кликабельные элементы t1, t2… — с координатами.\n' +
      'Нужно, когда интерфейс не отдаёт элементы доступности: игры, Citrix/RDP, саморисованные интерфейсы, PDF-подобные окна.\n' +
      'Возвращает и сплошной текст (удобно прочитать), и слова (удобно нажать).\n' +
      'Если текст мелкий и распознаётся плохо — повторите с scale=2 или 3.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно: w1, часть заголовка или имя программы. Пусто — активное.' },
        max_words: { type: 'integer', description: 'Сколько слов вернуть (по умолчанию 300).', minimum: 10, maximum: 1200 },
        scale: { type: 'number', description: 'Увеличение картинки перед распознаванием, 1–4. Помогает на мелком тексте.', minimum: 1, maximum: 4 }
      },
      required: []
    },
    execute: async function (toolCallId, params) {
      const r = await call('ocr', { window: params.window, max_words: params.max_words, scale: params.scale }, 30000);
      const head = 'окно «' + r.window.title + '» · слов: ' + r.words + ' · движок: ' + r.engine + ' · увеличение: ' + r.scale;
      return { content: [text(head + '\n\n' + r.text)], details: { window: r.window, words: r.words, engine: r.engine, scale: r.scale, capture: r.capture, elements: r.elements } };
    }
  });

  pi.registerTool({
    name: 'computer_screenshot',
    label: 'computer_screenshot',
    description:
      'Показать окно как картинку (PNG). Нужен, когда элементы интерфейса не читаются: игры, Citrix/RDP, саморисованные интерфейсы, а также для визуальной проверки результата.\n' +
      'annotate=true рисует на картинке подписи e1, e2… — тогда после картинки можно нажимать по этим идентификаторам или по координатам.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно: w1, часть заголовка или имя программы. Пусто — активное.' },
        annotate: { type: 'boolean', description: 'Подписать элементы прямо на картинке (по умолчанию false).' },
        max_width: { type: 'integer', description: 'Ширина картинки в пикселях, по умолчанию 1600.', minimum: 200, maximum: 2560 }
      },
      required: []
    },
    execute: async function (toolCallId, params) {
      const r = await call('screenshot', { window: params.window, annotate: params.annotate, max_width: params.max_width }, 30000);
      const head = 'окно «' + r.window.title + '» · ' + r.width + '×' + r.height + ' · ' + Math.round(r.bytes / 1024) + ' КБ' + (r.annotated ? ' · с подписями элементов' : '');
      return { content: [text(head), { type: 'image', data: r.image, mimeType: 'image/png' }], details: { window: r.window, width: r.width, height: r.height, bytes: r.bytes, annotated: r.annotated } };
    }
  });

  // --- действия ---

  pi.registerTool({
    name: 'computer_click',
    label: 'computer_click',
    description:
      'Нажать элемент. Указывайте element_id из computer_snapshot/computer_find — это надёжнее координат.\n' +
      'По умолчанию используется паттерн доступности (Invoke/Toggle/Select): мышь не двигается, фокус не крадётся, всплывшие окна не мешают. Координатный клик — только с force_mouse=true.\n' +
      'Если элемента нет в дереве, но видно на картинке — клик по x,y.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно. Нужно, если элемент задан по name/automation_id.' },
        element_id: { type: 'string', description: 'Идентификатор из снимка: e12.' },
        name: { type: 'string', description: 'Точное название элемента, если идентификатора нет.' },
        automation_id: { type: 'string', description: 'AutomationId элемента.' },
        x: { type: 'integer', description: 'Координата X (крайний случай).' },
        y: { type: 'integer', description: 'Координата Y (крайний случай).' },
        button: { type: 'string', description: 'left, right или middle. По умолчанию left.', enum: ['left', 'right', 'middle'] },
        double: { type: 'boolean', description: 'Двойной щелчок.' },
        force_mouse: { type: 'boolean', description: 'Принудительно кликать мышью, даже если доступен паттерн.' },
        offset: { type: 'string', description: 'Точка внутри элемента: left, right, top, bottom.', enum: ['left', 'right', 'top', 'bottom'] }
      },
      required: []
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      await ensureConsent(ctx, 'нажатие «' + (params.name || params.element_id || (params.x + ',' + params.y)) + '»');
      const r = await call('click', params, 20000);
      const what = r.name ? '«' + r.name + '»' : (r.at ? 'точка ' + r.at.join(',') : r.element);
      let tail = '';
      if (params.element_id && params.window) tail = await verifyAfter(params.window, null);
      return { content: [text('Нажато: ' + what + ' (' + r.how + ')' + tail)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_type',
    label: 'computer_type',
    description:
      'Ввести текст в поле. Укажите element_id — текст попадёт именно туда. Без указания элемента текст вводится туда, где стоит курсор (окно можно поднять, передав window).\n' +
      'Русский, любой юникод и длинные строки вводятся через буфер обмена и восстанавливают его после ввода.\n' +
      'replace=true заменит содержимое поля целиком, clear_first=true очистит поле перед вводом, submit=true нажмёт Enter после.',
    parameters: {
      type: 'object',
      properties: {
        text: { type: 'string', description: 'Что ввести.' },
        window: { type: 'string', description: 'Окно: поднять на передний план и вводить в активное поле.' },
        element_id: { type: 'string', description: 'Поле ввода из снимка: e7.' },
        name: { type: 'string', description: 'Название поля, если нет идентификатора.' },
        automation_id: { type: 'string', description: 'AutomationId поля.' },
        replace: { type: 'boolean', description: 'Заменить всё содержимое поля.' },
        clear_first: { type: 'boolean', description: 'Очистить поле (Ctrl+A, Delete) перед вводом.' },
        submit: { type: 'boolean', description: 'Нажать Enter после ввода.' }
      },
      required: ['text']
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      await ensureConsent(ctx, 'ввод текста (' + params.text.length + ' символов)');
      const r = await call('type', params, 25000);
      return { content: [text('Введено символов: ' + r.chars + ' (' + r.how + ')')], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_key',
    label: 'computer_key',
    description:
      'Нажать клавиши или сочетание: "ctrl+s", "alt+f4", "enter", "tab", "win+r", "ctrl+shift+esc". Несколько сочетаний подряд — через запятую: "ctrl+a, delete".\n' +
      'Горячие клавиши часто быстрее и надёжнее, чем поиск пункта меню мышью.',
    parameters: {
      type: 'object',
      properties: {
        keys: { type: 'string', description: 'Сочетания через запятую, например "ctrl+s" или "alt+tab, enter".' }
      },
      required: ['keys']
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      await ensureConsent(ctx, 'нажатие клавиш ' + params.keys);
      const r = await call('key', { keys: params.keys }, 20000);
      return { content: [text('Нажато: ' + r.keys)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_scroll',
    label: 'computer_scroll',
    description: 'Прокрутить содержимое окна или списка колесом мыши. Направление: up, down, left, right.',
    parameters: {
      type: 'object',
      properties: {
        window: { type: 'string', description: 'Окно.' },
        element_id: { type: 'string', description: 'Область прокрутки из снимка.' },
        x: { type: 'integer', description: 'Координата X точки прокрутки.' },
        y: { type: 'integer', description: 'Координата Y точки прокрутки.' },
        direction: { type: 'string', description: 'Направление.', enum: ['up', 'down', 'left', 'right'] },
        amount: { type: 'integer', description: 'Сколько шагов колеса (по умолчанию 3).', minimum: -20, maximum: 20 }
      },
      required: []
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      await ensureConsent(ctx, 'прокрутка');
      const r = await call('scroll', params, 20000);
      return { content: [text('Прокручено: ' + r.direction + ' × ' + Math.abs(r.amount))], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_focus',
    label: 'computer_focus',
    description: 'Поднять окно на передний план и развернуть, если свёрнуто. Нужно перед вводом текста с клавиатуры и перед снимком экрана.',
    parameters: {
      type: 'object',
      properties: { window: { type: 'string', description: 'Окно: w1, часть заголовка или имя программы.' } },
      required: ['window']
    },
    execute: async function (toolCallId, params) {
      const r = await call('focus', { window: params.window }, 15000);
      return { content: [text('Активно: «' + r.window.title + '»')], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_wait',
    label: 'computer_wait',
    description:
      'Дождаться события, вместо того чтобы спать. until=idle — интерфейс перестал меняться (после нажатия), until=element — появился элемент с таким текстом, until=window — открылось окно с таким заголовком.',
    parameters: {
      type: 'object',
      properties: {
        until: { type: 'string', description: 'Что ждать.', enum: ['idle', 'element', 'window'] },
        window: { type: 'string', description: 'Окно для until=idle и until=element.' },
        text: { type: 'string', description: 'Текст элемента или часть заголовка окна.' },
        timeout_ms: { type: 'integer', description: 'Предел ожидания в миллисекундах (по умолчанию 8000).', minimum: 200, maximum: 120000 }
      },
      required: ['until']
    },
    execute: async function (toolCallId, params) {
      const r = await call('wait', params, (params.timeout_ms || 8000) + 8000);
      if (r.waited === 'idle') {
        return { content: [text('Интерфейс стабилен (' + r.ms + ' мс)' + (r.timeout ? ', но предел ожидания истёк' : ''))], details: r };
      }
      if (r.waited === 'element') return { content: [text('Появился элемент за ' + r.ms + ' мс:\n' + r.hits.map((h) => h.eid + ' ' + h.type + ' "' + h.name + '"').join('\n'))], details: r };
      return { content: [text('Открылось окно «' + r.window.title + '» (' + r.window.id + ') за ' + r.ms + ' мс')], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_app',
    label: 'computer_app',
    description:
      'Запустить программу по имени или URI, закрыть окно программы, получить список запущенных программ с окнами.\n' +
      'Примеры target: "notepad", "calc", "explorer", "C:\\\\Program Files\\\\App\\\\app.exe", "ms-settings:", "https://example.com".',
    parameters: {
      type: 'object',
      properties: {
        action: { type: 'string', description: 'Что сделать.', enum: ['launch', 'close', 'list'] },
        target: { type: 'string', description: 'Имя программы, полный путь или URI (для launch).' },
        args: { type: 'string', description: 'Аргументы командной строки (для launch).' },
        window: { type: 'string', description: 'Окно для close.' }
      },
      required: ['action']
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      if (params.action !== 'list') await ensureConsent(ctx, ACTION_NAMES.app);
      const r = await call('app', params, 25000);
      if (r.action === 'list') {
        const body = r.processes.map((p) => p.process + ' · ' + p.title).join('\n');
        return { content: [text('Программ с окнами: ' + r.count + '\n\n' + body)], details: r };
      }
      if (r.action === 'close') return { content: [text('Закрыто: ' + r.process)], details: r };
      const w = r.window ? '\nОкно: ' + r.window.id + ' «' + r.window.title + '»' : '';
      return { content: [text('Запущено: ' + r.target + w)], details: r };
    }
  });

  pi.registerTool({
    name: 'computer_do',
    label: 'computer_do',
    description:
      'Выполнить несколько действий подряд за один вызов: [{op:"click",element_id:"e3"},{op:"type",text:"..."},{op:"key",keys:"enter"}].\n' +
      'Так быстрее и дешевле, чем по одному вызову на шаг. Останавливается на первой ошибке, если continue_on_error не задан.\n' +
      'Допустимые op: click, type, key, scroll, focus, wait.',
    parameters: {
      type: 'object',
      properties: {
        steps: {
          type: 'array',
          description: 'Шаги по порядку. Каждый шаг: {op, ...параметры соответствующего инструмента}.',
          items: { type: 'object', properties: { op: { type: 'string' } }, required: ['op'] }
        },
        continue_on_error: { type: 'boolean', description: 'Продолжать после ошибки.' }
      },
      required: ['steps']
    },
    execute: async function (toolCallId, params, signal, onUpdate, ctx) {
      await ensureConsent(ctx, 'цепочка из ' + params.steps.length + ' действий');
      const lines = [];
      const results = [];
      for (let i = 0; i < params.steps.length; i++) {
        const step = params.steps[i];
        const op = String(step.op || '');
        if (op === 'windows' || op === 'snapshot' || op === 'screenshot' || op === 'read' || op === 'find') {
          lines.push((i + 1) + '. ' + op + ' — пропущено (только наблюдающие инструменты)');
          continue;
        }
        try {
          const payload = Object.assign({}, step);
          delete payload.op;
          const r = await call(op, payload, 25000);
          results.push({ op: op, ok: true });
          const detail = r.how ? ' (' + r.how + ')' : '';
          lines.push((i + 1) + '. ' + op + ' — готово' + detail);
        } catch (e) {
          results.push({ op: op, ok: false, error: e.message });
          lines.push((i + 1) + '. ' + op + ' — ошибка: ' + e.message);
          if (!params.continue_on_error) break;
        }
      }
      return { content: [text(lines.join('\n'))], details: { results: results } };
    }
  });

  // --- состояние ---

  pi.registerTool({
    name: 'computer_state',
    label: 'computer_state',
    description: 'Проверить, работает ли движок управления компьютером и что он умеет. Полезно, если инструменты отвечают ошибкой.',
    parameters: { type: 'object', properties: {}, required: [] },
    execute: async function () {
      const r = await call('state', {}, 15000);
      const caps = Object.entries(r.capability || {}).map(([k, v]) => (v ? '+ ' : '- ') + k).join('\n');
      return { content: [text('Движок: ' + r.engine + ' v' + r.version + '\nPowerShell: ' + r.powershell + '\nОкон: ' + r.windows + '\nРазрешено управление: ' + (consented ? 'да' : 'ещё нет') + (revokeActive() ? ' (перехвачено пользователем)' : '') + '\n\nВозможности:\n' + caps)], details: r };
    }
  });

  // --- команда /computer ---

  pi.registerCommand('computer', {
    description: 'Управление компьютером: статус, разрешение, запрет',
    handler: async function (args, ctx) {
      const arg = String(args || '').trim().toLowerCase();
      if (arg === 'allow') {
        clearRevoke();
        consented = true;
        startPanicHotkey();
        ctx.ui.notify('Управление компьютером разрешено до конца сессии', 'info');
        return;
      }
      if (arg === 'revoke') {
        consented = false;
        try { fs.writeFileSync(REVOKE_FLAG, new Date().toISOString()); } catch { }
        ctx.ui.notify('Управление компьютером запрещено. Вернуть: /computer allow', 'warning');
        return;
      }
      const parts = ['Разрешение: ' + (consented ? 'выдано' : 'не выдано')];
      parts.push('Перехвачено пользователем: ' + (revokeActive() ? 'да' : 'нет'));
      parts.push('Движок: ' + (child ? 'запущен' : 'не запущен') + ' (' + ENGINE + ')');
      parts.push('Журнал: ' + logFile());
      parts.push('');
      parts.push('/computer allow — разрешить, /computer revoke — запретить и забрать управление');
      ctx.ui.notify(parts.join('\n'), 'info');
    }
  });

  // --- жизненный цикл ---

  pi.on('session_shutdown', async () => {
    stopEngine();
    if (hotkeyProc) { try { hotkeyProc.kill(); } catch { } hotkeyProc = null; }
  });
}
