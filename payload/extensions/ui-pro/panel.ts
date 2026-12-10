// panel — закреплённая панель ui-pro: три строки над редактором.
//
// Почему так, а не «закрепить штатную шапку»: в pi 1.9 шапка (headerContainer)
// лежит внутри documentContainer, который прокручивается вместе с чатом.
// Зато `ctx.ui.setWidget(..., { placement: "aboveEditor" })` монтируется в
// widgetContainerAbove — он в дереве интерфейса стоит рядом с редактором и
// футером, то есть вне прокручиваемой области. Поэтому панель закреплена
// штатным API, без правки бандла pi и без риска для `pi update`.
//
// Разделение с футером: полоса контекста и имя модели живут в футере (одно
// место, без дубля), а здесь — то, чего в футере нет:
//   1) история инструментов (последние вызовы с ✓/✗) — их не было видно,
//      потому что имена пролетали быстрее, чем их успеваешь прочитать;
//   2) текущий вызов с таймером (или только что завершённый — держим его
//      TOOL_RETENTION_MS, чтобы имя не исчезало мгновенно);
//   3) правки файлов и время прогона агента.

import { truncateToWidth, visibleWidth } from "@earendil-works/pi-tui";

import { composeColumn } from "./lib.mjs";
import type { ActivitySnapshot, ToolRun } from "./activity.mjs";

export const PANEL_KEY = "davinci-panel";

/** Сколько держим имя завершённого инструмента, чтобы его успели прочитать. */
export const TOOL_RETENTION_MS = 1500;

/** Сколько последних вызовов показываем в истории. */
const HISTORY_LIMIT = 5;
const SPACING = 2;

export interface PanelDeps {
  getCtx: () => any;
  getSnapshot: () => ActivitySnapshot;
  isBusy: () => boolean;
  now?: () => number;
}

function paint(theme: any, color: string, text: string): string {
  if (!text) return "";
  try {
    return theme.fg(color, text);
  } catch {
    return text;
  }
}

function strong(theme: any, text: string): string {
  try {
    return theme.bold(text);
  } catch {
    return text;
  }
}

function duration(ms: number): string {
  const total = Math.max(0, Math.floor(ms / 1000));
  const minutes = Math.floor(total / 60);
  const seconds = total % 60;
  return minutes > 0 ? minutes + ":" + String(seconds).padStart(2, "0") : total + "s";
}

/** Короткое имя инструмента: mcp__context7__query → context7/query. */
function displayName(name: string): string {
  if (!name.startsWith("mcp__")) return name;
  const rest = name.slice("mcp__".length);
  const cut = rest.indexOf("__");
  return cut > 0 ? rest.slice(0, cut) + "/" + rest.slice(cut + 2) : rest;
}

/** «✓» или «✗» для одного вызова. */
function mark(run: ToolRun, theme: any): string {
  return run.isError ? paint(theme, "error", "✗") : paint(theme, "success", "✓");
}

/**
 * Строка 1: история последних инструментов. Это ответ на «имена пролетают»:
 * даже быстрый вызов остаётся в списке, а не исчезает через кадр.
 * Порядок — от старых к новым, свежий справа.
 */
function historyText(snapshot: ActivitySnapshot, theme: any): string {
  const recent = snapshot.recent.slice(0, HISTORY_LIMIT).reverse();
  if (recent.length === 0) {
    return paint(theme, "dim", "история: ") + paint(theme, "dim", "—");
  }
  const parts = recent.map((run) => strong(theme, displayName(run.name)) + " " + mark(run, theme));
  return paint(theme, "dim", "история: ") + parts.join(paint(theme, "dim", " · "));
}

/** Строка 2: текущий вызов с таймером либо только что завершённый. */
function runningText(snapshot: ActivitySnapshot, busy: boolean, now: number, theme: any): string {
  const running = snapshot.running;
  if (running.length > 0) {
    const first: ToolRun = running[0];
    const elapsed = duration(now - first.startedAt);
    const more = running.length > 1 ? " +" + (running.length - 1) : "";
    return paint(theme, "warning", "⚙ ") + strong(theme, displayName(first.name)) + paint(theme, "dim", " " + elapsed + more);
  }

  // Инструмент уже закончился, но имя держим ещё немного: иначе быстрые вызовы
  // пролетают и их не успеть прочитать.
  const last = snapshot.recent[0];
  if (last && last.endedAt && now - last.endedAt < TOOL_RETENTION_MS) {
    const took = last.durationMs !== undefined ? last.durationMs + "ms" : duration(now - (last.startedAt || now));
    return mark(last, theme) + " " + strong(theme, displayName(last.name)) + paint(theme, "dim", " " + took);
  }

  if (busy) return paint(theme, "warning", "⚙ ") + paint(theme, "dim", "думает…");
  return paint(theme, "success", "✓ ") + paint(theme, "dim", "готов");
}

/** Правая часть строки 2: счётчики вызовов, ошибок и MCP. */
function toolsText(snapshot: ActivitySnapshot, theme: any): string {
  const tools = snapshot.tools;
  const parts: string[] = [];
  if (tools.calls > 0) parts.push("tools " + tools.calls);
  if (tools.errors > 0) parts.push(paint(theme, "error", "err " + tools.errors));
  const servers = Object.keys(tools.mcp);
  if (servers.length > 0) {
    const calls = servers.reduce((sum, name) => sum + tools.mcp[name].calls, 0);
    parts.push("mcp " + servers.length + "/" + calls);
  }
  return parts.length > 0 ? paint(theme, "dim", parts.join(" · ")) : "";
}

function filesText(snapshot: ActivitySnapshot, theme: any): string {
  const files = snapshot.files;
  if (files.files === 0 && files.unknown === 0) return paint(theme, "dim", "файлы: —");
  if (files.added === 0 && files.removed === 0 && files.unknown > 0) {
    return paint(theme, "dim", "файлы: " + (files.files || "?") + " (н/д по строкам)");
  }
  return (
    paint(theme, "dim", "файлы: ") +
    paint(theme, "success", "+" + files.added) +
    " " +
    paint(theme, "error", "−" + files.removed) +
    paint(theme, "dim", " (" + files.files + ")" + (files.unknown ? " · н/д " + files.unknown : ""))
  );
}

function sessionText(snapshot: ActivitySnapshot, theme: any, now: number): string {
  const agent = snapshot.agent;
  if (agent.runs === 0 || !agent.startedAt) return "";
  const end = agent.settledAt || now;
  return paint(theme, "dim", "run " + agent.runs + " · " + duration(Math.max(0, end - agent.startedAt)));
}

/**
 * Строки панели. Отдельная функция нужна тестам: их можно проверять без TUI,
 * передав фейковую тему и снапшот.
 */
export function panelLines(deps: PanelDeps, theme: any, width: number): string[] {
  const now = (deps.now ?? Date.now)();
  const snapshot = deps.getSnapshot();
  const busy = deps.isBusy();

  const line1 = truncateToWidth(historyText(snapshot, theme), width);

  const left2 = runningText(snapshot, busy, now, theme);
  const right2 = toolsText(snapshot, theme);
  const line2 = right2
    ? composeColumn(left2, right2, width, visibleWidth, truncateToWidth, SPACING)
    : truncateToWidth(left2, width);

  const left3 = filesText(snapshot, theme);
  const right3 = sessionText(snapshot, theme, now);
  const line3 = right3
    ? composeColumn(left3, right3, width, visibleWidth, truncateToWidth, SPACING)
    : truncateToWidth(left3, width);

  return [line1, line2, line3];
}

/** Фабрика компонента для ctx.ui.setWidget(..., { placement: "aboveEditor" }). */
export function makePanelFactory(deps: PanelDeps) {
  return function panelFactory(_ui: any, theme: any) {
    return {
      render(width: number): string[] {
        try {
          return panelLines(deps, theme, Math.max(1, Math.floor(width || 0)));
        } catch {
          return [paint(theme, "dim", "ui-pro: панель недоступна")];
        }
      },
      invalidate(): void {
        // Кэша нет: строки дешёвые, а состояние меняется на каждом событии.
      },
      dispose(): void {
        // Нечего освобождать.
      },
    };
  };
}
