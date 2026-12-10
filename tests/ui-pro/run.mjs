#!/usr/bin/env node
/**
 * tests/ui-pro/run.mjs — проверки оформления ui-pro.
 *
 * Часть 1 (всегда): чистая арифметика lib.mjs — полоса, подписи, анимация.
 * Часть 2 (если pi установлен): расширение загружается так же, как его грузит pi
 * (jiti + alias на @earendil-works/pi-tui), и мы смотрим на настоящий вывод
 * Markdown и настоящую строку состояния.
 *
 * Запуск: node tests/ui-pro/run.mjs
 */

import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";

import { detectLayout } from "../../payload/scripts/pi-layout.mjs";
import { ActivityStore, countLines } from "../../payload/extensions/ui-pro/activity.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, "..", "..");
const EXT_DIR = path.join(ROOT, "payload", "extensions", "ui-pro");
const PACKAGE_NAME = "@earendil-works/pi-coding-agent";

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

function findPiPackageDir() {
  // Активный экземпляр pi определяет тот же модуль, что и установщик:
  // управляемая установка (releases/<версия>) или глобальный npm-пакет.
  // Иначе тесты пропускались бы, хотя pi установлен (это и было багом).
  const layout = detectLayout();
  if (layout && layout.pkgDir && fs.existsSync(path.join(layout.pkgDir, "package.json"))) {
    return layout.pkgDir;
  }
  if (process.env.PI_PACKAGE_DIR) {
    const candidate = process.env.PI_PACKAGE_DIR;
    if (candidate && fs.existsSync(path.join(candidate, "package.json"))) return candidate;
  }
  return null;
}

const lib = await import(pathToFileURL(path.join(EXT_DIR, "lib.mjs")).href);

console.log("");
console.log("ui-pro: арифметика оформления");

check("formatTokens сокращает как штатный футер", () => {
  assert.equal(lib.formatTokens(999), "999");
  assert.equal(lib.formatTokens(2100), "2.1k");
  assert.equal(lib.formatTokens(43800), "44k");
  assert.equal(lib.formatTokens(262000), "262k");
  assert.equal(lib.formatTokens(2100000), "2.1M");
});

check("contextLevel: пороги 70 и 90", () => {
  assert.equal(lib.contextLevel(null), "idle");
  assert.equal(lib.contextLevel(12), "ok");
  assert.equal(lib.contextLevel(70), "ok");
  assert.equal(lib.contextLevel(70.1), "warn");
  assert.equal(lib.contextLevel(91), "danger");
});

check("contextLabel показывает проценты и окно", () => {
  assert.equal(lib.contextLabel(17.2, 262000), "17.2% / 262k");
  assert.equal(lib.contextLabel(null, 262000), "? / 262k");
});

check("полоса: заполнение по проценту и подпись по центру", () => {
  const layout = lib.barLayout({ percent: 50, width: 20, label: "" });
  assert.equal(layout.cells.length, 20);
  assert.equal(layout.filled, 10);
  assert.equal(lib.barText(layout).slice(0, 10), "██████████");
  assert.equal(lib.barText(layout).slice(10), "░░░░░░░░░░");

  const withLabel = lib.barLayout({ percent: 50, width: 20, label: "50.0% / 1k" });
  const text = lib.barText(withLabel);
  assert.equal(text.length, 20);
  const segment = " 50.0% / 1k ";
  const start = text.indexOf(segment);
  assert.ok(start > 0, "подпись не попала в полосу");
  const left = start;
  const right = 20 - start - segment.length;
  assert.ok(Math.abs(left - right) <= 1, "подпись не по центру: " + left + "/" + right);
});

check("полоса: неизвестный процент — пустая дорожка", () => {
  const layout = lib.barLayout({ percent: null, width: 10, label: "? / 1k" });
  assert.equal(layout.filled, 0);
  assert.equal(lib.barText(layout).indexOf("█"), -1);
});

check("renderBar группирует одинаковые клетки и зовёт нужный цвет", () => {
  const layout = lib.barLayout({ percent: 30, width: 10, label: "" });
  const paints = { fill: (t) => "[" + t + "]", empty: (t) => "{" + t + "}", label: (t) => "<" + t + ">" };
  const out = lib.renderBar(layout, paints);
  assert.equal(out, "[███]{░░░░░░░}");
});

check("animateName: волна цветов идёт справа налево", () => {
  const painters = [0, 1, 2, 3].map((n) => (ch) => String(n) + ch);
  assert.equal(lib.animateName("ABCD", 0, painters), "3A2B1C0D");
  assert.equal(lib.animateName("ABCD", 1, painters), "0A3B2C1D");
  assert.equal(lib.animateName("ABCD", 2, painters), "1A0B3C2D");
});

check("animateName не теряет широкие символы", () => {
  const painters = [(ch) => ch, (ch) => ch];
  assert.equal(lib.animateName("π测", 0, painters), "π测");
});

check("composeColumn прижимает правое к правому краю", () => {
  const measure = (s) => s.length;
  const truncate = (s, n) => (s.length <= n ? s : s.slice(0, n));
  const line = lib.composeColumn("left", "right", 20, measure, truncate);
  assert.equal(line.length, 20);
  assert.ok(line.endsWith("right"));
  assert.ok(line.startsWith("left"));
});

check("composeColumn ужимает левую часть, если места нет", () => {
  const measure = (s) => s.length;
  const truncate = (s, n) => (s.length <= n ? s : s.slice(0, n));
  const line = lib.composeColumn("x".repeat(40), "right", 20, measure, truncate);
  assert.ok(line.length <= 20, "строка шире терминала: " + line.length);
  assert.ok(line.endsWith("right"));
});

check("barWidthFor: узкий терминал — полосы нет", () => {
  assert.equal(lib.barWidthFor(10, { min: 14, max: 34 }), 0);
  assert.equal(lib.barWidthFor(20, { min: 14, max: 34 }), 20);
  assert.equal(lib.barWidthFor(60, { min: 14, max: 34 }), 34);
});

// ---------------------------------------------------------------------------
// Часть 1b: монитор активности (без pi — чистый node)
// ---------------------------------------------------------------------------

console.log("");
console.log("ui-pro: монитор активности");

check("activity: параллельные вызовы завершаются по toolCallId", () => {
  const store = new ActivityStore();
  store.toolStart({ toolCallId: "a", toolName: "read", args: { path: "/x" } });
  store.toolStart({ toolCallId: "b", toolName: "bash", args: { command: "ls" } });
  assert.equal(store.snapshot().running.length, 2);

  store.toolEnd({ toolCallId: "a", toolName: "read", durationMs: 12 });
  const snapshot = store.snapshot();
  assert.equal(snapshot.running.length, 1);
  assert.equal(snapshot.tools.calls, 2);
  assert.equal(snapshot.recent[0].durationMs, 12);
  assert.equal(snapshot.recent[0].isError, false);
});

check("activity: ошибки и MCP считаются раздельно", () => {
  const store = new ActivityStore();
  store.toolStart({ toolCallId: "1", toolName: "mcp__context7__query" });
  store.toolEnd({ toolCallId: "1", toolName: "mcp__context7__query", isError: true });
  store.toolStart({ toolCallId: "2", toolName: "mcp__context7__query" });
  store.toolEnd({ toolCallId: "2", toolName: "mcp__context7__query" });

  const snapshot = store.snapshot();
  assert.equal(snapshot.tools.errors, 1);
  assert.deepEqual(snapshot.tools.mcp.context7, { calls: 2, errors: 1 });
});

check("activity: countLines понимает edit, старую схему и write", () => {
  assert.deepEqual(countLines({ edits: [{ oldText: "a\nb", newText: "a\nb\nc" }] }), { added: 3, removed: 2 });
  assert.deepEqual(countLines({ oldText: "x", newText: "" }), { removed: 1, added: 0 });
  assert.deepEqual(countLines({ old_string: "a", new_string: "b\nc" }), { removed: 1, added: 2 });
  assert.deepEqual(countLines({ content: "a\nb\n" }), { added: 2, removed: 0 });
  assert.equal(countLines({ command: "ls" }), undefined);
  assert.equal(countLines(null), undefined);
});

check("activity: файлы и строки учитываются по edit/write, bash — «н/д»", () => {
  const store = new ActivityStore();
  store.toolStart({ toolCallId: "e1", toolName: "edit", args: { path: "/tmp/a" } });
  store.toolEnd({ toolCallId: "e1", toolName: "edit", args: { path: "/tmp/a", edits: [{ oldText: "a", newText: "a\nb" }] } });
  store.toolStart({ toolCallId: "e2", toolName: "edit", args: { path: "/tmp/a" } });
  store.toolEnd({ toolCallId: "e2", toolName: "edit", args: { path: "/tmp/a", edits: [{ oldText: "x\ny", newText: "x" }] } });
  store.toolStart({ toolCallId: "w1", toolName: "write", args: { path: "/tmp/b" } });
  store.toolEnd({ toolCallId: "w1", toolName: "write", args: { path: "/tmp/b", content: "1\n2\n3\n" } });
  store.toolStart({ toolCallId: "b1", toolName: "bash", args: { command: "sed -i s/a/b/ /tmp/c" } });
  store.toolEnd({ toolCallId: "b1", toolName: "bash", args: { command: "sed -i s/a/b/ /tmp/c" } });
  // edit без разбираемых аргументов: файл знаем, строки — нет
  store.toolStart({ toolCallId: "e3", toolName: "edit", args: { path: "/tmp/d" } });
  store.toolEnd({ toolCallId: "e3", toolName: "edit", args: { path: "/tmp/d" } });

  const files = store.snapshot().files;
  assert.equal(files.files, 3, "три уникальных файла");
  assert.equal(files.added, 6, "added: 2 + 1 + 3");
  assert.equal(files.removed, 3, "removed: 1 + 2 + 0");
  assert.equal(files.unknown, 1, "edit без аргументов — «н/д»");
});

check("activity: аргументы инструментов не сохраняются", () => {
  const store = new ActivityStore();
  const args = { path: "/tmp/secret.txt", content: "SECRET-LINE-XYZ" };
  store.toolStart({ toolCallId: "s1", toolName: "write", args });
  store.toolEnd({ toolCallId: "s1", toolName: "write", args });
  const dump = JSON.stringify(store.snapshot());
  assert.ok(!dump.includes("SECRET-LINE-XYZ"), "содержимое файла попало в состояние");
  assert.ok(!dump.includes("token"), "лишние поля в состоянии");
});

// ---------------------------------------------------------------------------
// Часть 2: живой pi
// ---------------------------------------------------------------------------

const piDir = findPiPackageDir();
if (!piDir) {
  console.log("");
  console.log("pi не найден — проверки настоящего вывода пропущены");
} else {
  // pi-tui лежит рядом с пакетом pi (управляемая установка — в
  // releases/<версия>/node_modules, npm — там же, где @earendil-works),
  // поэтому ищем через обычное разрешение модулей от package.json pi.
  const localRequire = createRequire(path.join(piDir, "package.json"));
  let tuiEntry = "";
  try {
    tuiEntry = localRequire.resolve("@earendil-works/pi-tui");
  } catch {
    const fallback = path.join(piDir, "node_modules", "@earendil-works", "pi-tui", "dist", "index.js");
    if (fs.existsSync(fallback)) tuiEntry = fallback;
  }
  const tui = tuiEntry && fs.existsSync(tuiEntry) ? await import(pathToFileURL(tuiEntry).href) : null;

  if (!tui) {
    console.log("");
    console.log("pi-tui не найден — проверки настоящего вывода пропущены");
  } else {
    console.log("");
    console.log("ui-pro: настоящий вывод pi (" + piDir + ")");

    const jitiEntry = pathToFileURL(localRequire.resolve("jiti")).href;
    const jitiModule = await import(jitiEntry);
    const createJiti = jitiModule.createJiti;
    const extensionPath = path.join(EXT_DIR, "index.ts");
    const jiti = createJiti(pathToFileURL(path.join(EXT_DIR, "package.json")).href, {
      moduleCache: false,
      alias: { "@earendil-works/pi-tui": tuiEntry },
    });
    const factory = await jiti.import(extensionPath, { default: true });

    const handlers = new Map();
    const commands = new Map();
    const fakePi = {
      on(name, handler) {
        const list = handlers.get(name) ?? [];
        list.push(handler);
        handlers.set(name, list);
        return () => {};
      },
      registerCommand(name, definition) {
        commands.set(name, definition);
      },
    };

    factory(fakePi);

    const emit = async (name, event) => {
      for (const handler of handlers.get(name) ?? []) await handler(event, state.ctx);
    };

    const usageOf = (input, output, cacheRead) => ({
      input,
      output,
      cacheRead,
      cacheWrite: 0,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
    });

    const state = {
      ctx: null,
      footerFactory: null,
      panelFactory: null,
      panelPlacement: null,
      notifies: [],
    };

    state.ctx = {
      mode: "tui",
      cwd: process.cwd(),
      model: { id: "Kibborg_Flash_v5.7", provider: "local", reasoning: false, contextWindow: 262000 },
      thinkingLevel: "off",
      sessionManager: {
        getCwd: () => path.join(os.homedir(), "work"),
        getSessionId: () => "session-1",
        getLeafId: () => "leaf-1",
        getEntryCount: () => 1,
        getSessionName: () => undefined,
        getEntries: () => [
          { type: "message", message: { role: "assistant", usage: usageOf(43000, 2100, 448000) } },
        ],
      },
      getContextUsage: () => ({ tokens: 45000, percent: 17.2, contextWindow: 262000 }),
      ui: {
        setFooter: (factoryFn) => {
          state.footerFactory = factoryFn;
        },
        setWidget: (key, content, options) => {
          if (key !== "davinci-panel") return;
          state.panelFactory = content;
          state.panelPlacement = options?.placement ?? null;
        },
        notify: (text) => {
          state.notifies.push(String(text));
        },
      },
    };

    await emit("session_start", { reason: "startup" });

    check("расширение ставит свою строку состояния", () => {
      assert.equal(typeof state.footerFactory, "function");
    });

    const makeTheme = () => ({
      fg: (token, text) => "\u001b[38;5;250m" + text + "\u001b[39m",
      bg: (_token, text) => text,
      bold: (text) => "\u001b[1m" + text + "\u001b[22m",
      italic: (text) => "\u001b[3m" + text + "\u001b[23m",
      underline: (text) => "\u001b[4m" + text + "\u001b[24m",
      strikethrough: (text) => "\u001b[9m" + text + "\u001b[29m",
      style: (text, options) => {
        const fg = options?.fg;
        const prefix = fg && fg.kind === "rgb" ? "\u001b[38;2;" + fg.r + ";" + fg.g + ";" + fg.b + "m" : "";
        const out = prefix + text + "\u001b[0m";
        return options?.bold ? "\u001b[1m" + out + "\u001b[22m" : out;
      },
    });

    const strip = (text) => tui.stripTerminalSequences(String(text));

    const renderFooter = (width) => {
      const component = state.footerFactory({ requestRender: () => {} }, makeTheme(), {
        getGitBranch: () => "main",
        getExtensionStatuses: () => new Map(),
        getAvailableProviderCount: () => 1,
        onBranchChange: () => () => {},
      });
      return { component, lines: component.render(width) };
    };

    const footer = renderFooter(134);
    const plainLines = footer.lines.map(strip);

    check("строка состояния: две строки, ширина не превышена", () => {
      assert.ok(footer.lines.length >= 2);
      for (const line of footer.lines) {
        assert.ok(tui.visibleWidth(line) <= 134, "строка шире 134: " + tui.visibleWidth(line));
      }
    });

    check("футер: полоса контекста и имя модели — единственный комплект", () => {
      const line = plainLines[1];
      assert.ok(line.includes("█"), "нет заполненной части полосы");
      assert.ok(line.includes("░"), "нет пустой части полосы");
      assert.ok(line.includes("17.2% / 262k"), "нет подписи контекста внутри полосы");
      assert.ok(line.trimEnd().endsWith("Kibborg_Flash_v5.7"), "имя модели не справа: …" + line.slice(-30));
      assert.ok(line.includes("CH99.1%") || line.includes("CH"), "нет статистики кэша");
    });

    check("строка состояния: узкий терминал не ломается", () => {
      const narrow = renderFooter(60);
      for (const line of narrow.lines) {
        assert.ok(tui.visibleWidth(line) <= 60, "ширина " + tui.visibleWidth(line));
      }
    });

    // --- markdown ---
    const mdTheme = {
      heading: (text) => text,
      link: (text) => text,
      linkUrl: (text) => text,
      code: (text) => text,
      codeBlock: (text) => text,
      codeBlockBorder: (text) => text,
      quote: (text) => text,
      quoteBorder: (text) => text,
      hr: (text) => text,
      listBullet: (text) => text,
      bold: (text) => text,
      italic: (text) => text,
      strikethrough: (text) => text,
      underline: (text) => text,
    };

    const markdown = [
      "## Что сделано",
      "",
      "- Скилл обновлён",
      "  - вложенный пункт",
      "- Второй пункт",
      "",
      "```bash",
      "pi update",
      "```",
      "",
    ].join("\n");

    const rendered = new tui.Markdown(markdown, 1, 0, mdTheme).render(80).map(strip);
    const plain = rendered.map((line) => line.trimEnd());

    check("markdown: блок кода в рамке без обратных кавычек", () => {
      assert.ok(!plain.some((line) => line.includes("```")), "остались ```");
      assert.ok(plain.some((line) => line.trimStart().startsWith("╭")), "нет верхней рамки");
      assert.ok(plain.some((line) => line.includes("bash") && line.includes("╭")), "в рамке нет языка");
      assert.ok(plain.some((line) => line.includes("│ pi update")), "код не внутри рамки");
      assert.ok(plain.some((line) => line.trimStart().startsWith("╰")), "нет нижней рамки");
    });

    check("markdown: список с «•»", () => {
      assert.ok(plain.some((line) => line.trimStart().startsWith("• Скилл обновлён")), "нет пункта с •");
      assert.ok(!plain.some((line) => line.trimStart().startsWith("- ")), "остались дефисы");
    });

    check("markdown: ширина рамки не выходит за экран", () => {
      for (const line of rendered) {
        assert.ok(tui.visibleWidth(line) <= 80, "шире 80: " + tui.visibleWidth(line));
      }
    });

    check("markdown: длинная строка кода переносится внутри рамки", () => {
      const longCode = "```js\nconst value = \"" + "x".repeat(200) + "\";\n```\n";
      const lines = new tui.Markdown(longCode, 1, 0, mdTheme).render(60).map(strip);
      for (const line of lines) {
        assert.ok(tui.visibleWidth(line) <= 60, "шире 60: " + tui.visibleWidth(line));
      }
      assert.ok(lines.some((line) => line.includes("│")), "нет рамки");
    });

    // --- анимация имени (в футере) и задержка имени инструмента (в панели) ---
    const renderPanel = (width) => {
      assert.equal(typeof state.panelFactory, "function", "панель не установлена");
      return state.panelFactory({ requestRender: () => {} }, makeTheme()).render(width);
    };

    const idle = strip(renderFooter(134).lines[1]);
    await emit("agent_start", {});
    const busy1 = renderFooter(134).lines[1];
    await new Promise((resolve) => setTimeout(resolve, 300));
    const busy2 = renderFooter(134).lines[1];
    await emit("agent_settled", {});

    check("футер: пока модель работает, имя переливается цветами", () => {
      assert.ok(strip(busy1).includes("Kibborg_Flash_v5.7"), "имя пропало");
      const colors = new Set(busy1.match(/\u001b\[38;2;\d+;\d+;\d+m/g) ?? []);
      assert.ok(colors.size >= 2, "цветов меньше двух: " + colors.size);
      assert.notEqual(busy1, busy2, "цвет не сдвигается между кадрами");
    });

    check("футер: в покое имя спокойное", () => {
      assert.ok(idle.includes("Kibborg_Flash_v5.7"));
      assert.ok(!idle.includes("\u001b[38;2;"), "в покое остались цвета волны");
    });

    check("команда /ui зарегистрирована", () => {
      assert.ok(commands.has("ui"));
    });

    // --- закреплённая панель ---
    check("панель: закреплена над редактором, а не в прокрутке", () => {
      assert.equal(state.panelPlacement, "aboveEditor", "placement: " + state.panelPlacement);
    });

    const panel80 = renderPanel(80).map(strip);
    check("панель: три строки, первая — история, ширина не превышена", () => {
      assert.equal(panel80.length, 3);
      assert.ok(panel80[0].includes("история:"), panel80[0]);
      assert.ok(!panel80[0].includes("█"), "в панели осталась вторая полоса контекста");
      for (const line of panel80) {
        assert.ok(tui.visibleWidth(line) <= 80, "шире 80: " + tui.visibleWidth(line));
      }
    });

    check("панель: узкий терминал не ломается", () => {
      const lines = renderPanel(24).map(strip);
      assert.equal(lines.length, 3);
      for (const line of lines) {
        assert.ok(tui.visibleWidth(line) <= 24, "шире 24: " + tui.visibleWidth(line));
      }
    });

    // Имитация работы: агент стартовал, пошёл bash, затем правка файла.
    await emit("agent_start", {});
    await emit("tool_execution_start", { toolCallId: "p1", toolName: "bash", args: { command: "ls" } });
    await emit("tool_execution_update", { toolCallId: "p1", partialResult: "..." });
    const panelBusy = renderPanel(80).map(strip);
    check("панель: во время работы виден инструмент", () => {
      assert.ok(panelBusy[1].includes("bash"), panelBusy[1]);
    });

    await emit("tool_execution_end", { toolCallId: "p1", toolName: "bash", durationMs: 42, args: { command: "ls" } });
    await emit("tool_execution_start", { toolCallId: "p2", toolName: "write", args: { path: "/tmp/a" } });
    await emit("tool_execution_end", { toolCallId: "p2", toolName: "write", durationMs: 5, args: { path: "/tmp/a", content: "1\n2\n" } });
    await emit("agent_settled", {});

    const panelAfter = renderPanel(80).map(strip);
    check("панель: после правки файла видны строки и счётчик инструментов", () => {
      assert.ok(panelAfter[2].includes("+2"), panelAfter[2]);
      assert.ok(panelAfter[1].includes("tools 2"), panelAfter[1]);
    });

    state.notifies.length = 0;
    await commands.get("ui").handler("stats", state.ctx);
    check("/ui stats: статистика инструментов и файлов", () => {
      const text = state.notifies.join("\n");
      assert.ok(text.includes("инструментов: 2"), text);
      assert.ok(text.includes("write"), text);
      assert.ok(text.includes("файлы: +2"), text);
    });

    await commands.get("ui").handler("off", state.ctx);
    check("/ui off: панель и футер сняты", () => {
      assert.equal(state.panelFactory, undefined);
      assert.equal(state.footerFactory, undefined);
    });

    await commands.get("ui").handler("on", state.ctx);
    check("/ui on: панель вернулась на место", () => {
      assert.equal(typeof state.panelFactory, "function");
      assert.equal(state.panelPlacement, "aboveEditor");
    });

    // --- задержка имени инструмента ---
    const panelModule = await jiti.import(path.join(EXT_DIR, "panel.ts"));
    const baseNow = Date.now();
    const fixedSnapshot = {
      running: [],
      recent: [{ id: "r1", name: "edit", startedAt: baseNow - 300, endedAt: baseNow - 100, durationMs: 200, isError: false, updates: 0 }],
      tools: { calls: 1, errors: 0, byTool: { edit: 1 }, mcp: {} },
      files: { files: 1, added: 2, removed: 0, unknown: 0 },
      agent: { runs: 1, startedAt: baseNow - 1000 },
    };
    const linesAt = (now, busy) =>
      panelModule
        .panelLines(
          { getCtx: () => state.ctx, getSnapshot: () => fixedSnapshot, isBusy: () => busy, now: () => now },
          makeTheme(),
          80,
        )
        .map(strip);

    check("панель: имя инструмента держится после завершения", () => {
      assert.ok(linesAt(baseNow, true)[1].includes("edit"), "имя инструмента не показано сразу после конца");
      assert.ok(linesAt(baseNow + 5000, true)[1].includes("думает"), "через 5 с имя всё ещё висит");
      assert.ok(linesAt(baseNow + 5000, false)[1].includes("готов"), "в покое нет «готов»");
      assert.ok(linesAt(baseNow, false)[1].includes("edit"), "в покое имя пропало сразу");
    });
  }
}

console.log("");
if (failures.length > 0) {
  console.log("Провалено: " + failures.length + " из " + (passed + failures.length));
  for (const failure of failures) console.log(" - " + failure.name + ": " + failure.error.message);
  process.exit(1);
}
console.log("Все проверки пройдены: " + passed);
