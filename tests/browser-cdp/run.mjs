// Интеграционные тесты browser-cdp на реальном Chrome (CDP 9222) и локальном стенде.
// Запуск: node tests/browser-cdp/run.mjs
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import setup from '../../payload/extensions/browser-cdp.ts';
import { startServers } from './server.mjs';

const tools = new Map();
setup({
  registerTool(tool) {
    tools.set(tool.name, tool);
  },
  registerCommand() {},
  on() {}
});

const opened = [];
let pass = 0;
let fail = 0;
const failures = [];

async function call(name, args) {
  const tool = tools.get(name);
  if (!tool) throw new Error('нет инструмента ' + name);
  return tool.execute('test-call', args || {});
}

function details(res) {
  return res.details || {};
}

async function expectError(fn, code) {
  try {
    await fn();
  } catch (e) {
    const message = String((e && e.message) || e);
    assert.ok(message.startsWith(code), 'ждали ' + code + ', получили: ' + message);
    return;
  }
  throw new Error('ждали ошибку ' + code + ', но вызов прошёл');
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function test(name, fn) {
  try {
    await fn();
    pass++;
    console.log('PASS  ' + name);
  } catch (e) {
    fail++;
    failures.push(name + ': ' + String((e && e.message) || e));
    console.log('FAIL  ' + name + ' :: ' + String((e && e.message) || e));
  }
}

const servers = await startServers();
const page = (p) => servers.main + p;

async function open(url, tabId) {
  const res = await call('browser_open', tabId ? { url, tab_id: tabId } : { url });
  const data = details(res);
  if (!tabId) opened.push(data.tab_id);
  return data;
}

try {
  await test('CDP доступен и вкладки перечисляются', async () => {
    const res = await call('browser_tabs', {});
    assert.ok(Array.isArray(details(res).tabs));
  });

  await test('browser_open открывает вкладку и возвращает URL', async () => {
    const data = await open(page('/'));
    assert.ok(data.tab_id, 'нет tab_id');
    assert.equal(data.url, page('/'));
    assert.equal(data.new_tab, true);
  });

  const indexTab = opened[0];

  await test('browser_read отдаёт текст всей страницы (кириллица)', async () => {
    const res = await call('browser_read', { tab_id: indexTab, max_chars: 20000 });
    const data = details(res);
    assert.ok(data.text.includes('ёжик'), 'нет текста с кириллицей');
    assert.ok(data.text.includes('Йошкар-Ола'));
    assert.match(data.revision, /^[0-9a-f]{8}$/);
    assert.equal(data.truncated, false);
  });

  let modalId = '';

  await test('browser_snapshot находит кнопку по роли и имени', async () => {
    const res = await call('browser_snapshot', { tab_id: indexTab, role: 'button', text: 'Открыть модаль' });
    const data = details(res);
    assert.equal(data.items.length, 1, 'ожидали одну кнопку');
    assert.equal(data.items[0].role, 'button');
    assert.ok(data.items[0].name.includes('Открыть модаль'));
    modalId = data.items[0].id;
  });

  await test('browser_action click + browser_assert подтверждают модаль', async () => {
    const clicked = await call('browser_action', { action: 'click', tab_id: indexTab, element_id: modalId });
    const data = details(clicked);
    assert.equal(data.action, 'click');
    assert.ok((data.changed.popups || []).length >= 1, 'не увидели появившийся диалог');
    const checked = await call('browser_assert', { tab_id: indexTab, text: 'Модальное окно открыто', timeout_ms: 3000 });
    assert.equal(details(checked).ok, true);
  });

  await test('browser_read сохраняет таблицу, список и код', async () => {
    const table = await open(page('/table'));
    const res = await call('browser_read', { tab_id: table.tab_id, max_chars: 20000 });
    const text = details(res).text;
    assert.ok(text.includes('| Модель | Год | Цена |'), 'таблица не в GFM');
    assert.ok(text.includes('- Первый пункт'), 'список потерян');
    assert.ok(text.includes('\`\`\`js'), 'блок кода потерян');
  });

  let formTab = '';
  let fieldId = '';

  await test('browser_action type проходит проверку в controlled-поле', async () => {
    const form = await open(page('/form'));
    formTab = form.tab_id;
    const snap = await call('browser_snapshot', { tab_id: formTab, role: 'textbox' });
    const items = details(snap).items;
    assert.ok(items.length >= 1, 'поле не найдено');
    fieldId = items[0].id;
    const typed = await call('browser_action', { action: 'type', tab_id: formTab, element_id: fieldId, text: 'Иван' });
    assert.ok(['insertText', 'setter'].includes(details(typed).typed_via));
    const ok = await call('browser_assert', { tab_id: formTab, element_id: fieldId, expect: 'value', value: 'Иван', timeout_ms: 3000 });
    assert.equal(details(ok).ok, true, 'значение поля не удержалось');
  });

  await test('browser_action press Enter не ломает страницу', async () => {
    const res = await call('browser_action', { action: 'press', tab_id: formTab, key: 'Enter' });
    assert.equal(details(res).action, 'press');
  });

  await test('клик по кнопке формы даёт ожидаемый текст', async () => {
    const snap = await call('browser_snapshot', { tab_id: formTab, role: 'button', text: 'Отправить' });
    const items = details(snap).items;
    assert.ok(items.length >= 1, 'кнопка отправки не найдена');
    await call('browser_action', { action: 'click', tab_id: formTab, element_id: items[0].id });
    const ok = await call('browser_assert', { tab_id: formTab, text: 'Форма отправлена: Иван', timeout_ms: 4000 });
    assert.equal(details(ok).ok, true);
  });

  await test('устаревший element_id даёт STALE_ELEMENT', async () => {
    await open(page('/table'), indexTab);
    await expectError(() => call('browser_action', { action: 'click', tab_id: indexTab, element_id: modalId }), 'STALE_ELEMENT');
  });

  let longTab = '';
  let firstCursor = 0;

  await test('browser_read отдаёт длинный документ частями', async () => {
    const long = await open(page('/long'));
    longTab = long.tab_id;
    const first = await call('browser_read', { tab_id: longTab, max_chars: 5000 });
    const data = details(first);
    assert.ok(data.total > 100000, 'страница не выглядит длинной: ' + data.total);
    assert.equal(data.truncated, true);
    firstCursor = data.next_cursor;
    const second = await call('browser_read', { tab_id: longTab, max_chars: 5000, cursor: firstCursor });
    assert.ok(details(second).text.length > 0);
    assert.notEqual(details(second).text, data.text);
  });

  await test('устаревший cursor даёт CURSOR_STALE после навигации', async () => {
    const third = await call('browser_read', { tab_id: longTab, max_chars: 3000, cursor: firstCursor + 5000 });
    const cursor = details(third).next_cursor;
    await open(page('/table'), longTab);
    await expectError(() => call('browser_read', { tab_id: longTab, max_chars: 3000, cursor }), 'CURSOR_STALE');
  });

  await test('Shadow DOM читается и кнопка в тени нажимается', async () => {
    const shadow = await open(page('/shadow'));
    const tab = shadow.tab_id;
    const read = await call('browser_read', { tab_id: tab, max_chars: 20000 });
    assert.ok(details(read).text.includes('сиреневая лиса'), 'текст из Shadow DOM не прочитан');
    const snap = await call('browser_snapshot', { tab_id: tab, text: 'Кнопка в тени' });
    const items = details(snap).items;
    assert.ok(items.length >= 1, 'кнопка в тени не найдена');
    await call('browser_action', { action: 'click', tab_id: tab, element_id: items[0].id });
    const ok = await call('browser_assert', { tab_id: tab, text: 'Теневая кнопка нажата', timeout_ms: 3000 });
    assert.equal(details(ok).ok, true);
  });

  await test('same-origin iframe читается, чужой помечается', async () => {
    const frames = await open(page('/iframe'));
    const res = await call('browser_read', { tab_id: frames.tab_id, max_chars: 30000 });
    const data = details(res);
    assert.ok(data.text.includes('бирюзовый слон'), 'свой фрейм не прочитан');
    assert.equal(data.text.includes('красный кит'), false, 'чужой фрейм не должен читаться');
    assert.ok((data.limits.crossFrames || 0) >= 1, 'чужой фрейм не отмечен в ограничениях');
  });

  await test('клик открывает новую вкладку и это видно в результате', async () => {
    const nt = await open(page('/newtab'));
    const snap = await call('browser_snapshot', { tab_id: nt.tab_id, text: 'Открыть таблицу' });
    const items = details(snap).items;
    assert.ok(items.length >= 1);
    const clicked = await call('browser_action', { action: 'click', tab_id: nt.tab_id, element_id: items[0].id });
    const data = details(clicked);
    assert.ok((data.changed.new_tabs || []).length >= 1, 'новая вкладка не замечена');
    for (const tab of data.changed.new_tabs) opened.push(tab.tab_id);
  });

  await test('browser_search scope=tabs находит кириллицу без переключения вкладок', async () => {
    const found = await call('browser_search', { query: 'бирюзовый слон', scope: 'tabs', limit: 5 });
    const data = details(found);
    assert.ok(data.results.some((r) => String(r.url).includes('/iframe')), 'не нашли фразу во фреймовой вкладке');
    await open(page('/'));
    const found2 = await call('browser_search', { query: 'ёжик', scope: 'tabs', limit: 5 });
    assert.ok(details(found2).results.some((r) => r.url === page('/')), 'не нашли кириллицу на главной');
  });

  await test('browser_search не находит того, чего нет', async () => {
    const res = await call('browser_search', { query: 'фиолетовый бегемот', scope: 'tabs', limit: 5 });
    const data = details(res);
    assert.ok(data.scanned > 0, 'не просмотрели ни одной вкладки');
    assert.equal(data.results.length, 0);
  });

  await test('browser_close не закрывает чужую вкладку без force', async () => {
    const tabs = details(await call('browser_tabs', {})).tabs;
    const foreign = tabs.find((tab) => !tab.owned);
    if (!foreign) {
      console.log('      (чужих вкладок нет — проверка пропущена)');
      return;
    }
    await expectError(() => call('browser_close', { tab_id: foreign.tab_id }), 'FORBIDDEN');
  });

  await test('browser_close закрывает свою вкладку', async () => {
    await call('browser_close', { tab_id: longTab });
    const tabs = details(await call('browser_tabs', {})).tabs;
    assert.equal(tabs.some((tab) => tab.tab_id === longTab), false);
    const at = opened.indexOf(longTab);
    if (at >= 0) opened.splice(at, 1);
  });

  await test('нет браузера — ошибка CDP_UNAVAILABLE, а не падение', async () => {
    const script =
      "import('./payload/extensions/browser-cdp.ts')" +
      ".then((m)=>{const t=[];m.default({registerTool:(x)=>t.push(x),registerCommand(){},on(){}});return t[0].execute('x',{});})" +
      ".then(()=>{console.log('NO_ERROR');})" +
      ".catch((e)=>{console.log(String(e.message).split(':')[0]);});";
    const run = spawnSync(process.execPath, ['-e', script], {
      cwd: process.cwd(),
      env: Object.assign({}, process.env, { PI_CDP_URL: 'http://127.0.0.1:1' }),
      encoding: 'utf8'
    });
    assert.ok(run.stdout.includes('CDP_UNAVAILABLE'), 'ожидали CDP_UNAVAILABLE, получили: ' + run.stdout + run.stderr);
  });

  await test('browser_search scope=web обрабатывает выдачу или капчу', async () => {
    const res = await call('browser_search', { query: 'pi coding agent earendil works', scope: 'web', limit: 5 });
    const data = details(res);
    assert.ok(['ok', 'captcha', 'empty'].includes(data.status), 'неожиданный статус: ' + data.status);
    if (data.tab_id) opened.push(data.tab_id);
    if (data.status === 'ok') {
      assert.ok(data.items.length > 0);
      assert.ok(data.items.every((item) => /^https?:/i.test(item.url)));
    } else {
      console.log('      (web-поиск вернул ' + data.status + ' — это допустимо)');
    }
  });
} finally {
  for (const tabId of opened.reverse()) {
    try {
      await call('browser_close', { tab_id: tabId });
    } catch {
      // вкладку уже закрыли или она не наша
    }
  }
  servers.close();
}

console.log('');
console.log('Итог: пройдено ' + pass + ', провалено ' + fail);
if (fail) {
  console.log('Провалы:');
  for (const line of failures) console.log('  - ' + line);
  process.exit(1);
}
process.exit(0);
