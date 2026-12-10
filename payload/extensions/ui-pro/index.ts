// ui-pro — аккуратный интерфейс pi: рендер сообщений как в просмотрщике .md,
// полоса контекста в строке состояния и «бегущее» имя модели, пока она работает.
//
// Почему расширение, а не правка бандла: pi подключает `@earendil-works/pi-tui`
// с диска, поэтому подмена методов `Markdown` из расширения действует на весь
// интерфейс и переживает `pi update` (в отличие от правки dist/bundle).
//
// Что делает:
//   1) markdown: блоки кода рисуются рамкой с языком (без обратных кавычек),
//      Маркированный список получает «•»;
//   2) строка состояния: полоса заполнения контекста, число — по центру полосы;
//   3) пока модель работает (agent_start…agent_settled), буквы её имени
//      переливаются четырьмя цветами, волна бежит справа налево.
//
// Отключить целиком: переменная окружения PI_UI_PRO=0.

import fs from "node:fs";
import os from "node:os";
import path from "node:path";

import { Markdown, parseColor, truncateToWidth, visibleWidth, wrapTextWithAnsi } from "@earendil-works/pi-tui";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

import { animateName, barLayout, barWidthFor, composeColumn, contextLabel, contextLevel, formatTokens, renderBar } from "./lib.mjs";
import { ActivityStore } from "./activity.mjs";
import { PANEL_KEY, TOOL_RETENTION_MS, makePanelFactory } from "./panel.ts";

const DISABLED = /^(0|off|false|no)$/i.test(String(process.env.PI_UI_PRO || ""));
const FRAME_MS = 110;
const BAR_MIN = 14;
const BAR_MAX = 34;

// Четыре цвета волны: бирюзовый, фиолетовый, розовый, янтарный.
// Подобраны так, чтобы читаться и на тёмном, и на светлом фоне.
const WAVE_COLORS = ["#22d3ee", "#a78bfa", "#f472b6", "#fbbf24"];

// ---------------------------------------------------------------------------
// Markdown: блоки кода рамкой, «•» вместо дефиса в списках
// ---------------------------------------------------------------------------

/** Сколько колонок занимает строка с учётом ANSI. */
function widthOf(text: string): number {
  return visibleWidth(String(text));
}

/** Рамка вокруг блока кода: язык в верхней границе, код с отступом внутри. */
function renderCodeBlock(theme: any, token: any, width: number, nextTokenType?: string): string[] {
  const border = typeof theme?.codeBlockBorder === "function" ? theme.codeBlockBorder : (text: string) => text;
  const plainCode = typeof theme?.codeBlock === "function" ? theme.codeBlock : (text: string) => text;
  const rawCode = String(token?.text ?? "").replace(/\n+$/, "");
  const source = String(token?.lang || "").trim().split(/\s+/)[0] || "";

  let body: string[];
  if (typeof theme?.highlightCode === "function") {
    try {
      const highlighted = theme.highlightCode(rawCode, token?.lang);
      body = Array.isArray(highlighted) && highlighted.length > 0 ? highlighted : rawCode.split("\n").map(plainCode);
    } catch {
      body = rawCode.split("\n").map(plainCode);
    }
  } else {
    body = rawCode.split("\n").map(plainCode);
  }
  if (body.length === 0) body = [""];

  // Ширина рамки: по самой длинной строке кода, но не шире доступного места
  // и не уже 24 колонок (иначе язык не помещается в шапку).
  const naturalInner = Math.max(...body.map((line) => widthOf(line)), 0) + 2;
  const boxWidth = Math.max(12, Math.min(width, Math.max(24, Math.min(naturalInner + 2, 96))));
  const innerWidth = Math.max(4, boxWidth - 4);

  const codeLines: string[] = [];
  for (const line of body) {
    const parts = wrapTextWithAnsi(line, innerWidth);
    if (parts.length === 0) codeLines.push("");
    else for (const part of parts) codeLines.push(part);
  }

  const header = source ? "\u256d\u2500 " + source + " " : "\u256d\u2500";
  const headerFill = Math.max(0, boxWidth - widthOf(header) - 1);
  const lines: string[] = [border(header + "\u2500".repeat(headerFill) + "\u256e")];

  for (const line of codeLines) {
    const padding = " ".repeat(Math.max(0, innerWidth - widthOf(line)));
    lines.push(border("\u2502 ") + line + padding + border(" \u2502"));
  }

  lines.push(border("\u2570" + "\u2500".repeat(Math.max(0, boxWidth - 2)) + "\u256f"));
  if (nextTokenType && nextTokenType !== "space") lines.push("");
  return lines;
}

/** Подмена методов класса Markdown. Возвращает функцию откката. */
function installMarkdownPreview(): () => void {
  const proto: any = Markdown.prototype;
  const originalRenderToken = proto.renderToken;
  if (typeof originalRenderToken !== "function") return () => {};
  if (proto.__uiProPatched) return () => {};

  proto.renderToken = function (token: any, width: number, nextTokenType?: string, styleContext?: any) {
    try {
      if (token && token.type === "code") {
        return renderCodeBlock(this.theme, token, width, nextTokenType);
      }
      if (token && token.type === "list") {
        // Штатный renderList берёт маркер из исходника только при
        // preserveOrderedListMarkers; включаем его и подменяем «-» на «•».
        const previousOptions = this.options;
        const previousMarker = this.getUnorderedListMarker;
        try {
          this.options = { ...previousOptions, preserveOrderedListMarkers: true };
          this.getUnorderedListMarker = () => "\u2022 ";
          return originalRenderToken.call(this, token, width, nextTokenType, styleContext);
        } finally {
          this.options = previousOptions;
          this.getUnorderedListMarker = previousMarker;
        }
      }
    } catch {
      // Любая неожиданность в новом pi — рисуем как раньше, но не ломаем сообщение.
    }
    return originalRenderToken.call(this, token, width, nextTokenType, styleContext);
  };

  proto.__uiProPatched = true;
  return () => {
    proto.renderToken = originalRenderToken;
    proto.__uiProPatched = false;
  };
}

// ---------------------------------------------------------------------------
// Статистика сессии для строки состояния
// ---------------------------------------------------------------------------

interface Totals {
  input: number;
  output: number;
  cacheRead: number;
  cacheWrite: number;
  cost: number;
  cacheHit: number | undefined;
}

interface Stats {
  totals: Totals;
  percent: number | null;
  contextWindow: number;
}

function collectTotals(ctx: any): Totals {
  const totals: Totals = { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, cost: 0, cacheHit: undefined };
  let entries: any[] = [];
  try {
    entries = ctx?.sessionManager?.getEntries?.() ?? [];
  } catch {
    entries = [];
  }

  for (const entry of entries) {
    let usage: any;
    if (entry?.type === "usage") {
      usage = entry.usage;
    } else if (entry?.type === "message") {
      const message = entry.message;
      if (message?.role === "assistant" || message?.role === "toolResult") usage = message.usage;
      if (message?.role === "assistant" && message.usage) {
        const prompt = (message.usage.input || 0) + (message.usage.cacheRead || 0) + (message.usage.cacheWrite || 0);
        if (prompt > 0) totals.cacheHit = ((message.usage.cacheRead || 0) / prompt) * 100;
      }
    } else if (entry?.type === "branch_summary" || entry?.type === "compaction") {
      usage = entry.usage;
    }
    if (!usage) continue;
    totals.input += usage.input || 0;
    totals.output += usage.output || 0;
    totals.cacheRead += usage.cacheRead || 0;
    totals.cacheWrite += usage.cacheWrite || 0;
    totals.cost += typeof usage.cost?.total === "number" ? usage.cost.total : 0;
  }
  return totals;
}

/** Пересчёт дорогой части (обход всех записей) только когда сессия изменилась. */
function makeStatsReader() {
  let cacheKey = "";
  let cached: Stats | undefined = undefined;

  return function read(ctx: any): Stats {
    const manager = ctx?.sessionManager;
    let key = "";
    try {
      key = [manager?.getSessionId?.(), manager?.getLeafId?.(), manager?.getEntryCount?.(), ctx?.model?.id ?? ""].join("|");
    } catch {
      key = "";
    }
    if (cached && key && key === cacheKey) return cached;

    let usage: any;
    try {
      usage = ctx?.getContextUsage?.();
    } catch {
      usage = undefined;
    }

    const stats: Stats = {
      totals: collectTotals(ctx),
      percent: usage && typeof usage.percent === "number" ? usage.percent : null,
      contextWindow: usage?.contextWindow ?? ctx?.model?.contextWindow ?? 0,
    };
    if (key) {
      cacheKey = key;
      cached = stats;
    }
    return stats;
  };
}

/** Включено ли автосжатие — чтобы показать «авто» рядом с полосой. */
function readAutoCompact(): boolean {
  const dir = process.env.PI_CODING_AGENT_DIR || path.join(os.homedir(), ".pi", "agent");
  try {
    const raw = fs.readFileSync(path.join(dir, "settings.json"), "utf8").replace(/^\uFEFF/, "");
    const settings = JSON.parse(raw);
    return settings?.compaction?.enabled !== false;
  } catch {
    return true;
  }
}

// ---------------------------------------------------------------------------
// Расширение
// ---------------------------------------------------------------------------

export default function (pi: ExtensionAPI) {
  if (DISABLED) return;

  const state = { busy: false, phase: 0 };
  const readStats = makeStatsReader();
  const activity = new ActivityStore();

  let footer: { tui: any; requestRender: () => void } | null = null;
  let panelUi: { requestRender: () => void } | null = null;
  let latestCtx: any = null;
  let timer: any = null;
  let retainTimer: any = null;
  let autoCompact = true;
  let markdownRestore: (() => void) | null = null;
  let enabled = true;

  const repaint = () => {
    try {
      footer?.requestRender();
      panelUi?.requestRender();
    } catch {
      // интерфейс мог закрыться между кадрами
    }
  };

  const stopTimer = () => {
    if (timer) {
      clearInterval(timer);
      timer = null;
    }
  };

  const startTimer = () => {
    if (timer) return;
    timer = setInterval(() => {
      if (!state.busy) return;
      state.phase = (state.phase + 1) % WAVE_COLORS.length;
      repaint();
    }, FRAME_MS);
    if (typeof timer?.unref === "function") timer.unref();
  };

  const setBusy = (busy: boolean) => {
    state.busy = busy;
    if (busy) {
      state.phase = 0;
      startTimer();
    } else {
      stopTimer();
    }
    repaint();
  };

  const buildFooter = (ctx: any, tui: any, theme: any, footerData: any) => {
    const wave = WAVE_COLORS.map((hex) => {
      let color: any;
      try {
        color = parseColor(hex);
      } catch {
        color = undefined;
      }
      return (text: string) => (color ? theme.style(text, { fg: color, bold: true }) : theme.bold(text));
    });

    return {
      render(width: number): string[] {
        try {
          return renderFooter({ ctx: latestCtx ?? ctx, theme, footerData, width, wave });
        } catch {
          return [truncateToWidth(theme.fg("dim", "ui-pro"), width)];
        }
      },
      invalidate() {},
      dispose() {
        if (footer && footer.tui === tui) footer = null;
      },
    };
  };

  const renderFooter = (args: { ctx: any; theme: any; footerData: any; width: number; wave: Array<(text: string) => string> }): string[] => {
    const { ctx, theme, footerData, width, wave } = args;
    const stats = readStats(ctx);

    // ---- левая часть: каталог и накопленная статистика ----
    let pwd = "";
    try {
      pwd = String(ctx?.sessionManager?.getCwd?.() ?? ctx?.cwd ?? "");
    } catch {
      pwd = "";
    }
    const home = process.env.HOME || process.env.USERPROFILE;
    if (home && pwd.toLowerCase().startsWith(String(home).toLowerCase())) {
      pwd = "~" + pwd.slice(String(home).length);
    }
    try {
      const branch = footerData?.getGitBranch?.();
      if (branch) pwd = pwd + " (" + branch + ")";
      const sessionName = ctx?.sessionManager?.getSessionName?.();
      if (sessionName) pwd = pwd + " \u2022 " + sessionName;
    } catch {
      // git может быть недоступен — каталог всё равно покажем
    }

    const statsParts: string[] = [];
    if (stats.totals.input) statsParts.push("\u2191" + formatTokens(stats.totals.input));
    if (stats.totals.output) statsParts.push("\u2193" + formatTokens(stats.totals.output));
    if (stats.totals.cacheRead) statsParts.push("R" + formatTokens(stats.totals.cacheRead));
    if (stats.totals.cacheWrite) statsParts.push("W" + formatTokens(stats.totals.cacheWrite));
    if (stats.totals.cacheHit !== undefined) statsParts.push("CH" + stats.totals.cacheHit.toFixed(1) + "%");
    if (stats.totals.cost > 0) statsParts.push("$" + stats.totals.cost.toFixed(3));

    const label = contextLabel(stats.percent, stats.contextWindow);
    const level = contextLevel(stats.percent);
    const fillPaint =
      level === "danger" ? (text: string) => theme.fg("error", text) : level === "warn" ? (text: string) => theme.fg("warning", text) : (text: string) => theme.fg("success", text);
    const painters = {
      fill: fillPaint,
      empty: (text: string) => theme.fg("borderMuted", text),
      label: (text: string) => theme.bold(theme.fg("text", text)),
    };

    // ---- правая часть: имя модели (+ полоса контекста перед ним) ----
    let modelName = "no-model";
    try {
      modelName = ctx?.model?.id || "no-model";
      const reasoning = Boolean(ctx?.model?.reasoning);
      const thinking = String(ctx?.thinkingLevel ?? "off");
      if (reasoning && thinking && thinking !== "off") modelName += " \u2022 " + thinking;
      if ((footerData?.getAvailableProviderCount?.() ?? 0) > 1 && ctx?.model?.provider) {
        modelName = "(" + ctx.model.provider + ") " + modelName;
      }
    } catch {
      // модель ещё не выбрана
    }

    const nameText = state.busy ? animateName(modelName, state.phase, wave) : theme.fg("muted", modelName);
    const autoText = autoCompact ? theme.fg("dim", " \u0430\u0432\u0442\u043e") : "";
    const autoWidth = autoCompact ? 5 : 0;

    const statsLine = theme.fg("dim", statsParts.join(" "));

    // Сколько места остаётся между статистикой и именем модели — там и живёт полоса.
    const available = width - widthOf(statsLine) - widthOf(nameText) - autoWidth - 3;
    const barWidth = barWidthFor(available, { min: BAR_MIN, max: BAR_MAX });

    let middle: string;
    if (barWidth > 0) {
      middle = renderBar(barLayout({ percent: stats.percent, width: barWidth, label }), painters);
    } else {
      // Полосе не хватило места — оставляем те же числа, но ближе к имени модели,
      // чтобы длинная статистика не съедала их при усечении.
      middle = fillPaint(label);
    }

    const buildRight = (withAuto: boolean) => [middle, withAuto ? autoText : "", nameText].filter(Boolean).join(" ");
    let right = buildRight(true);
    if (widthOf(statsLine) + widthOf(right) + 2 > width) right = buildRight(false);

    const pwdLine = truncateToWidth(theme.fg("dim", pwd), width, theme.fg("dim", "..."));

    // Между статистикой и полосой — свободное место; имя модели остаётся справа.
    const contentLine = composeColumn(statsLine, right, width, widthOf, truncateToWidth);

    const lines: string[] = [pwdLine, contentLine];

    try {
      const statuses = footerData?.getExtensionStatuses?.();
      if (statuses && statuses.size > 0) {
        const text = Array.from(statuses.values())
          .map((value: any) => String(value).replace(/[\r\n\t]+/g, " ").replace(/ +/g, " ").trim())
          .join(" ");
        if (text) lines.push(truncateToWidth(text, width, theme.fg("dim", "...")));
      }
    } catch {
      // статусы расширений — не повод падать
    }

    return lines;
  };

  const installFooter = (ctx: any) => {
    if (ctx?.mode !== "tui" || typeof ctx?.ui?.setFooter !== "function") return;
    ctx.ui.setFooter((tui: any, theme: any, footerData: any) => {
      footer = { tui, requestRender: () => tui.requestRender() };
      try {
        const unsubscribe = footerData?.onBranchChange?.(() => tui.requestRender());
        const component = buildFooter(ctx, tui, theme, footerData);
        return {
          render: component.render,
          invalidate: component.invalidate,
          dispose: () => {
            try {
              unsubscribe?.();
            } catch {
              // подписка могла быть уже снята
            }
            component.dispose();
          },
        };
      } catch {
        return buildFooter(ctx, tui, theme, footerData);
      }
    });
  };

  // Закреплённая панель. setWidget с placement "aboveEditor" попадает в
  // widgetContainerAbove — он в дереве интерфейса pi лежит вне прокручиваемого
  // documentContainer (там шапка и чат), поэтому панель не уезжает при скролле.
  const installPanel = (ctx: any) => {
    if (ctx?.mode !== "tui" || typeof ctx?.ui?.setWidget !== "function") return;
    const factory = makePanelFactory({
      getCtx: () => latestCtx ?? ctx,
      getSnapshot: () => activity.snapshot(),
      isBusy: () => state.busy,
    });
    try {
      ctx.ui.setWidget(
        PANEL_KEY,
        (ui: any, theme: any) => {
          panelUi = ui;
          return factory(ui, theme);
        },
        { placement: "aboveEditor" },
      );
    } catch {
      // в старых версиях pi виджетов может не быть — панель просто не покажется
    }
  };

  const removePanel = (ctx: any) => {
    panelUi = null;
    try {
      if (ctx?.mode === "tui" && typeof ctx?.ui?.setWidget === "function") {
        ctx.ui.setWidget(PANEL_KEY, undefined);
      }
    } catch {
      // нечего убирать
    }
  };

  const statsReport = (_ctx: any) => {
    const snapshot = activity.snapshot();
    const lines: string[] = ["ui-pro: статистика сессии"];
    lines.push("• запусков агента: " + snapshot.agent.runs);
    lines.push(
      "• инструментов: " + snapshot.tools.calls +
        (snapshot.tools.errors ? " (ошибок " + snapshot.tools.errors + ")" : ""),
    );
    const byTool = Object.entries(snapshot.tools.byTool)
      .sort((a, b) => b[1] - a[1])
      .slice(0, 8);
    if (byTool.length > 0) {
      lines.push("• по инструментам: " + byTool.map(([name, count]) => name + " " + count).join(", "));
    }
    const servers = Object.entries(snapshot.tools.mcp);
    if (servers.length > 0) {
      lines.push(
        "• MCP: " +
          servers.map(([name, st]) => name + " " + st.calls + (st.errors ? "/" + st.errors : "")).join(", "),
      );
    }
    if (snapshot.files.files > 0 || snapshot.files.unknown > 0) {
      lines.push(
        "• файлы: +" + snapshot.files.added + " −" + snapshot.files.removed +
          ", файлов " + snapshot.files.files +
          (snapshot.files.unknown ? ", без построчного учёта: " + snapshot.files.unknown : ""),
      );
    } else {
      lines.push("• файлы: изменений не учтено (или менялись только через bash)");
    }
    const last = snapshot.recent.slice(0, 4);
    if (last.length > 0) {
      lines.push(
        "• последние: " +
          last
            .map((run) => run.name + (run.isError ? "✗" : "") + (run.durationMs !== undefined ? " " + run.durationMs + "ms" : ""))
            .join(", "),
      );
    }
    lines.push("• панель: " + (panelUi ? "закреплена над редактором" : "не установлена"));
    lines.push("Строки по файлам — оценка по аргументам edit/write, не diff по диску.");
    return lines.join("\n");
  };

  const applyUi = (ctx: any) => {
    if (!markdownRestore) markdownRestore = installMarkdownPreview();
    autoCompact = readAutoCompact();
    installFooter(ctx);
    installPanel(ctx);
  };

  // ---- события ----
  pi.on("session_start", (_event, ctx) => {
    latestCtx = ctx;
    if (!enabled) return;
    applyUi(ctx);
  });

  pi.on("agent_start", (_event, ctx) => {
    latestCtx = ctx;
    activity.agentStart();
    setBusy(true);
  });

  pi.on("agent_settled", (_event, ctx) => {
    latestCtx = ctx;
    activity.agentSettled();
    setBusy(false);
  });

  // Мониторинг инструментов: только фактические события pi, без подписки на
  // mcp_servers_change (она означала бы, что расширение отвечает за MCP).
  pi.on("tool_execution_start", (event: any, ctx: any) => {
    latestCtx = ctx;
    activity.toolStart(event);
    repaint();
  });

  pi.on("tool_execution_update", (event: any) => {
    activity.toolUpdate(event);
    repaint();
  });

  pi.on("tool_execution_end", (event: any, ctx: any) => {
    latestCtx = ctx;
    activity.toolEnd(event);
    repaint();
    // Имя инструмента держим на экране ещё немного (TOOL_RETENTION_MS):
    // без этого быстрые вызовы пролетают и их не прочитать.
    if (retainTimer) clearTimeout(retainTimer);
    retainTimer = setTimeout(() => {
      retainTimer = null;
      repaint();
    }, TOOL_RETENTION_MS + 100);
    if (typeof retainTimer?.unref === "function") retainTimer.unref();
  });

  pi.on("model_select", (_event, ctx) => {
    latestCtx = ctx;
    repaint();
  });

  pi.on("thinking_level_select", (_event, ctx) => {
    latestCtx = ctx;
    repaint();
  });

  pi.on("session_shutdown", (_event, ctx) => {
    setBusy(false);
    stopTimer();
    if (retainTimer) {
      clearTimeout(retainTimer);
      retainTimer = null;
    }
    removePanel(ctx);
  });

  pi.registerCommand("ui", {
    description:
      "\u0418\u043d\u0442\u0435\u0440\u0444\u0435\u0439\u0441 ui-pro: /ui \u2014 \u0441\u0442\u0430\u0442\u0443\u0441, /ui stats \u2014 \u0441\u0442\u0430\u0442\u0438\u0441\u0442\u0438\u043a\u0430, /ui off \u2014 \u0432\u044b\u043a\u043b\u044e\u0447\u0438\u0442\u044c, /ui on \u2014 \u0432\u043a\u043b\u044e\u0447\u0438\u0442\u044c",
    handler: async (args: string, ctx: any) => {
      const action = String(args || "").trim().toLowerCase();
      if (action === "off" || action === "\u0432\u044b\u043a\u043b") {
        enabled = false;
        stopTimer();
        state.busy = false;
        markdownRestore?.();
        markdownRestore = null;
        if (ctx?.mode === "tui" && typeof ctx.ui.setFooter === "function") ctx.ui.setFooter(undefined);
        removePanel(ctx);
        latestCtx = ctx;
        ctx.ui.notify("ui-pro \u0432\u044b\u043a\u043b\u044e\u0447\u0435\u043d: \u043e\u0444\u043e\u0440\u043c\u043b\u0435\u043d\u0438\u0435 pi \u0432\u0435\u0440\u043d\u0443\u043b\u043e\u0441\u044c \u043a \u0448\u0442\u0430\u0442\u043d\u043e\u043c\u0443", "info");
        return;
      }
      if (action === "on" || action === "\u0432\u043a\u043b") {
        enabled = true;
        latestCtx = ctx;
        applyUi(ctx);
        ctx.ui.notify("ui-pro \u0432\u043a\u043b\u044e\u0447\u0451\u043d", "info");
        return;
      }
      if (action === "stats" || action === "\u0441\u0442\u0430\u0442" || action === "\u0441\u0442\u0430\u0442\u0438\u0441\u0442\u0438\u043a\u0430") {
        latestCtx = ctx;
        ctx.ui.notify(statsReport(ctx), "info");
        return;
      }
      const usage = ctx.getContextUsage?.();
      const percent = usage && typeof usage.percent === "number" ? usage.percent.toFixed(1) + "%" : "?";
      ctx.ui.notify(
        "ui-pro: " + (enabled ? "\u0432\u043a\u043b\u044e\u0447\u0451\u043d" : "\u0432\u044b\u043a\u043b\u044e\u0447\u0435\u043d") + "\n" +
          "\u2022 \u043a\u043e\u0434 \u0432 \u0441\u043e\u043e\u0431\u0449\u0435\u043d\u0438\u044f\u0445 \u2014 \u0440\u0430\u043c\u043a\u043e\u0439, \u0441\u043f\u0438\u0441\u043a\u0438 \u2014 \u0441 \u00ab\u2022\u00bb\n" +
          "\u2022 \u043a\u043e\u043d\u0442\u0435\u043a\u0441\u0442: " + percent + " \u0438\u0437 " + formatTokens(usage?.contextWindow ?? 0) +
          "\n\u2022 \u0430\u043d\u0438\u043c\u0430\u0446\u0438\u044f \u0438\u043c\u0435\u043d\u0438: " + (enabled ? "\u0432\u043a\u043b\u044e\u0447\u0435\u043d\u0430" : "\u0432\u044b\u043a\u043b\u044e\u0447\u0435\u043d\u0430") +
          "\n\u2022 \u043f\u0430\u043d\u0435\u043b\u044c \u043d\u0430\u0434 \u0440\u0435\u0434\u0430\u043a\u0442\u043e\u0440\u043e\u043c: " + (panelUi ? "\u0437\u0430\u043a\u0440\u0435\u043f\u043b\u0435\u043d\u0430" : "\u043d\u0435 \u0443\u0441\u0442\u0430\u043d\u043e\u0432\u043b\u0435\u043d\u0430") +
          "\n\u2022 /ui stats \u2014 \u0441\u0442\u0430\u0442\u0438\u0441\u0442\u0438\u043a\u0430 \u0438\u043d\u0441\u0442\u0440\u0443\u043c\u0435\u043d\u0442\u043e\u0432 \u0438 \u0444\u0430\u0439\u043b\u043e\u0432",
        "info",
      );
    },
  });
}
