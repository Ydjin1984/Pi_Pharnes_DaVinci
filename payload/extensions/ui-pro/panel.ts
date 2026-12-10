// panel — закреплённая панель ui-pro: три строки над редактором.
//
// Почему так, а не «закрепить штатную шапку»: в pi 1.9 шапка (headerContainer)
// лежит внутри documentContainer, который прокручивается вместе с чатом.
// Зато `ctx.ui.setWidget(..., { placement: "aboveEditor" })` монтируется в
// widgetContainerAbove — он в дереве интерфейса стоит рядом с редактором и
// футером, то есть вне прокручиваемой области. Поэтому панель закреплена
// штатным API, без правки бандла pi и без риска для `pi update`.
//
// Панель ничего не «изобретает»: контекст, модель и токены берутся из ctx,
// активность — из ActivityStore (activity.mjs), цвета — из темы pi.

import { visibleWidth, truncateToWidth } from "@earendil-works/pi-tui";

import { barLayout, composeColumn, contextLabel, contextLevel } from "./lib.mjs";
import type { ActivitySnapshot, ToolRun } from "./activity.mjs";

export const PANEL_KEY = "davinci-panel";

const BAR_MIN = 14;
const BAR_MAX = 34;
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

function contextText(ctx: any, theme: any, width: number): string {
  let percent: number | null = null;
  let contextWindow = 0;
  try {
    const usage = ctx?.getContextUsage?.();
    if (usage && typeof usage.percent === "number") percent = usage.percent;
    contextWindow = Number(usage?.contextWindow) || Number(ctx?.model?.contextWindow) || 0;
  } catch {
    // контекст ещё не посчитан — покажем «?»
  }

  const label = contextLabel(percent, contextWindow);
  const barWidth = Math.min(BAR_MAX, Math.max(BAR_MIN, Math.floor(width / 3)));
  if (width < 46) return paint(theme, "dim", label);

  const layout = barLayout({ percent, width: barWidth, label });
  const level = contextLevel(percent);
  const fillColor = level === "danger" ? "error" : level === "warn" ? "warning" : "success";
  let text = "";
  for (const cell of layout.cells) {
    if (cell.kind === "fill") text += paint(theme, fillColor, cell.ch);
    else if (cell.kind === "empty") text += paint(theme, "borderMuted", cell.ch);
    else text += strong(theme, cell.ch);
  }
  return text;
}

function modelText(ctx: any, theme: any): string {
  let name = "no-model";
  try {
    name = ctx?.model?.id || "no-model";
    const thinking = String(ctx?.thinkingLevel ?? "off");
    if (ctx?.model?.reasoning && thinking && thinking !== "off") name += " • " + thinking;
  } catch {
    // модель ещё не выбрана
  }
  return paint(theme, "accent", "◆ ") + strong(theme, name);
}

function runningText(snapshot: ActivitySnapshot, busy: boolean, now: number, theme: any): string {
  const running = snapshot.running;
  if (running.length > 0) {
    const first: ToolRun = running[0];
    const elapsed = duration(now - first.startedAt);
    const more = running.length > 1 ? " +" + (running.length - 1) : "";
    return paint(theme, "warning", "⚙ ") + first.name + paint(theme, "dim", " " + elapsed + more);
  }
  if (busy) return paint(theme, "warning", "⚙ ") + paint(theme, "dim", "думает…");
  return paint(theme, "success", "✓ ") + paint(theme, "dim", "готов");
}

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
  const text = "run " + agent.runs + " · " + duration(Math.max(0, end - agent.startedAt));
  return paint(theme, "dim", text);
}

/**
 * Строки панели. Отдельная функция нужна тестам: их можно проверять без TUI,
 * передав фейковую тему и снапшот.
 */
export function panelLines(deps: PanelDeps, theme: any, width: number): string[] {
  const now = (deps.now ?? Date.now)();
  const ctx = deps.getCtx();
  const snapshot = deps.getSnapshot();
  const busy = deps.isBusy();

  const left1 = modelText(ctx, theme);
  const right1 = contextText(ctx, theme, width);
  const line1 = composeColumn(left1, right1, width, visibleWidth, truncateToWidth, SPACING);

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
