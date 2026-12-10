// build-info — версия сборки Pi Pharnes DaVinci и её обновление.
//
// Зачем отдельно от `pi update`: pi вызывает наш сценарий обновления только
// когда обновляется сам pi. Пока pi свежий, изменения сборки не приезжали
// вообще. Поэтому версия сборки живёт отдельно и обновляется командой /build.
//
// С версии 1.9 официальный pi ставится «управляемо» (releases/<версия>) и
// обновляется своим механизмом — selfUpdateCommand мы для него не ставим.
// Значит, после `pi update` новый релиз pi оказывается без русского меню.
// Чтобы надстройка не отваливалась, при старте сессии расширение сравнивает
// версию активного pi с той, для которой перевод уже применён, и при
// расхождении запускает pi-overlay-sync.mjs (накат поверх официального pi).

import { spawn } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const AGENT_DIR = path.join(os.homedir(), '.pi', 'agent');
const LOCAL_FILE = path.join(AGENT_DIR, 'build-version.json');
const UPDATER = path.join(AGENT_DIR, 'scripts', 'pi-self-update.ps1');

// Надстройка: та же метка, что в payload/scripts/pi-layout.mjs.
const OVERLAY_TAG = 'ru-1';
const OVERLAY_STATE = path.join(AGENT_DIR, 'overlay-state.json');
const OVERLAY_SCRIPT = path.join(AGENT_DIR, 'scripts', 'pi-overlay-sync.mjs');

// Версию читаем через API GitHub: raw кешируется на 5 минут, и сразу после
// публикации обновление «не видит» новую версию. API отдаёт состояние ветки.
const REMOTE_VERSION_API = 'https://api.github.com/repos/Ydjin1984/Pi_Pharnes_DaVinci/contents/VERSION?ref=main';
const REMOTE_VERSION_RAW = 'https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/VERSION';
const GH_HEADERS = { 'User-Agent': 'PiPharnesDaVinci', 'Accept': 'application/vnd.github.raw' };

function readLocal() {
  try {
    // BOM может остаться от Windows PowerShell — снимаем, иначе JSON.parse упадёт
    const raw = fs.readFileSync(LOCAL_FILE, 'utf8').replace(/^\uFEFF/, '');
    const data = JSON.parse(raw);
    return data && data.version ? data : null;
  } catch {
    return null;
  }
}

function compare(a, b) {
  const pa = String(a).split('.').map((n) => Number(n) || 0);
  const pb = String(b).split('.').map((n) => Number(n) || 0);
  for (let i = 0; i < 3; i++) {
    if (pa[i] > pb[i]) return 1;
    if (pa[i] < pb[i]) return -1;
  }
  return 0;
}

// --- официальный pi и состояние нашей надстройки ---------------------------
// Управляемая установка (pi 1.9+) держит активный релиз в
// ~/.pi/agent/install/releases/<версия>, а текущий номер — в current-version.
function managedPiVersion() {
  const root = process.env.PI_MANAGED_INSTALL_ROOT || path.join(AGENT_DIR, 'install');
  try {
    return fs.readFileSync(path.join(root, 'current-version'), 'utf8').replace(/^\uFEFF/, '').trim();
  } catch {
    return '';
  }
}

function readOverlayState() {
  try {
    const data = JSON.parse(fs.readFileSync(OVERLAY_STATE, 'utf8').replace(/^\uFEFF/, ''));
    return data && typeof data === 'object' ? data : null;
  } catch {
    return null;
  }
}

function needsOverlaySync() {
  const version = managedPiVersion();
  // Для npm-установки перевод накатывает наш selfUpdateCommand в pi update.
  if (!version) return false;
  const state = readOverlayState();
  return !state || state.piVersion !== version || state.overlay !== OVERLAY_TAG || state.status !== 'ok';
}

function startOverlaySync() {
  if (!fs.existsSync(OVERLAY_SCRIPT)) return false;
  try {
    const child = spawn(process.execPath, [OVERLAY_SCRIPT, '--quiet'], {
      detached: true,
      stdio: 'ignore',
      windowsHide: true,
    });
    child.unref();
    return true;
  } catch {
    return false;
  }
}

async function fetchRemoteVersion() {
  try {
    const res = await fetch(REMOTE_VERSION_API, { headers: GH_HEADERS, signal: AbortSignal.timeout(15000) });
    if (res.ok) return { version: (await res.text()).trim(), source: 'api' };
  } catch {
    // нет сети или API недоступен — пробуем raw
  }
  try {
    const res = await fetch(REMOTE_VERSION_RAW + '?t=' + Date.now(), { signal: AbortSignal.timeout(15000) });
    if (res.ok) return { version: (await res.text()).trim(), source: 'raw' };
  } catch {
    // остаётся только сообщить, что проверить не удалось
  }
  return null;
}

function runUpdater() {
  return new Promise((resolve) => {
    if (!fs.existsSync(UPDATER)) {
      resolve({ ok: false, out: 'не найден ' + UPDATER + ' — переустановите сборку' });
      return;
    }
    let out = '';
    let child;
    try {
      // Кодировку задаём до запуска сценария: при перенаправлении вывода
      // PowerShell 5.1 пишет в кодировке консоли (cp866), и русский текст
      // приходит в Node как мусор.
      const quoted = UPDATER.replace(/'/g, "''");
      const command = "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; & '" + quoted + "' -BuildOnly";
      child = spawn(process.env.PI_UIA_POWERSHELL || 'powershell.exe',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', command],
        { windowsHide: true });
    } catch (e) {
      resolve({ ok: false, out: e.message });
      return;
    }
    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (d) => { out += d; });
    child.stderr.on('data', (d) => { out += d; });
    child.on('error', (e) => resolve({ ok: false, out: out + '\n' + e.message }));
    child.on('close', (code) => resolve({ ok: code === 0, out: out }));
  });
}

function tailOf(text, lines) {
  const all = String(text || '').trim().split('\n').filter((s) => s.trim());
  return all.slice(-lines).join('\n');
}

export default function (pi) {
  // Официальный pi обновился сам (pi update) — новый релиз пришёл без русского
  // меню. Накатываем надстройку заново, в фоне: старт pi не задерживаем и
  // ничего не ломаем, если что-то пойдёт не так.
  pi.on('session_start', async (_event, ctx) => {
    try {
      if (!needsOverlaySync()) return;
      if (!startOverlaySync()) return;
      ctx.ui.notify(
        'pi ' + managedPiVersion() + ': накатываю надстройку Pi Pharnes DaVinci поверх новой версии.\n' +
          'Меню по "/" станет русским после перезапуска pi.',
        'info',
      );
    } catch {
      // расширение не должно мешать запуску pi
    }
  });

  pi.registerCommand('build', {
    description: 'Версия сборки: /build — проверить обновления, /build update — обновить',
    handler: async function (args, ctx) {
      const action = String(args || '').trim().toLowerCase();

      if (action === 'update' || action === 'обновить') {
        if (process.platform !== 'win32') {
          ctx.ui.notify('Обновление сборки на этой платформе выполняется установщиком:\n' +
            'curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash', 'warning');
          return;
        }
        ctx.ui.notify('Обновляю сборку Pi Pharnes DaVinci…', 'info');
        const result = await runUpdater();
        const local = readLocal();
        const now = local ? local.version : 'неизвестна';
        // GitHub может отдать закешированный ответ сразу после публикации —
        // это не ошибка обновления, а повод повторить позже.
        const cacheNote = /кеш GitHub|более старая версия/i.test(result.out);
        const text = result.ok
          ? 'Сборка обновлена. Версия: ' + now + '\n\n' + tailOf(result.out, 5)
          : (cacheNote ? 'GitHub отдаёт закешированную версию. Ничего не изменено.\n\n'
            : 'Обновить не удалось.\n\n') + tailOf(result.out, 8);
        ctx.ui.notify(text, result.ok ? 'info' : (cacheNote ? 'warning' : 'error'));
        return;
      }

      const local = readLocal();
      const info = await fetchRemoteVersion();

      if (!info) {
        ctx.ui.notify('Версия сборки: ' + (local ? local.version : 'неизвестна') +
          '\nНе удалось проверить обновления — нет сети или GitHub недоступен.', 'warning');
        return;
      }

      const remote = info.version;
      // Если версию дал резервный raw-канал, кеш GitHub мог отдать старое
      // состояние — об этом честнее сказать, чем молча показать «последняя».
      const stale = info.source === 'raw'
        ? '\n\nПроверено по резервному каналу (API исчерпал лимит запросов): GitHub кеширует до 5 минут.'
        : '';

      if (!local) {
        ctx.ui.notify('Версия установленной сборки неизвестна (установлена до версионирования).\n' +
          'В репозитории: ' + remote + '\n\nВыполните /build update — поставится текущая версия.', 'warning');
        return;
      }

      if (compare(remote, local.version) > 0) {
        ctx.ui.notify('Доступна новая версия сборки: ' + local.version + ' -> ' + remote +
          '\n\nВыполните /build update', 'warning');
        return;
      }

      const when = local.installedAt ? '\nУстановлена: ' + String(local.installedAt).slice(0, 19).replace('T', ' ') : '';
      // Два слоя установки: официальный pi и наша надстройка поверх него.
      const piVersion = managedPiVersion();
      const overlay = readOverlayState();
      const overlayOk = Boolean(overlay && overlay.status === 'ok' && overlay.piVersion === piVersion);
      const layers =
        '\n\npi: ' +
        (piVersion ? piVersion + ' (официальная установка)' : 'npm-пакет') +
        (piVersion
          ? '\nнадстройка: ' + (overlayOk ? 'накатана' : 'не накатана — выполните /build update')
          : '\nнадстройка: применяется при pi update');
      ctx.ui.notify('Сборка ' + local.version + ' — последняя.' + when + layers + stale, 'info');
    }
  });
}
