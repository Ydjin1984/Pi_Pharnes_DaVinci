// activity.mjs — учёт реальных событий агента для панели ui-pro.
//
// Источник данных — только Extension API pi: tool_execution_start / _update /
// _end, agent_start / agent_settled. Ничего не подслушиваем, MCP-серверы не
// перерегистрируем, на mcp_servers_change не подписываемся (это отметило бы
// расширение как отвечающее за подключение серверов).
//
// Что намеренно НЕ храним: аргументы инструментов, содержимое файлов, промпты,
// токены и ключи. Остаются только имя инструмента, путь, длительность, признак
// ошибки и посчитанные строки — этого хватает для статистики и нечего утекать
// в логи или снимок экрана.
//
// Файл специально на чистом JS: логика не зависит от pi, её проверяют обычным
// node (tests/ui-pro/run.mjs) на любой платформе.

/**
 * @typedef {Object} ToolRun
 * @property {string} id
 * @property {string} name
 * @property {string} [parentId]
 * @property {number} startedAt
 * @property {number} [endedAt]
 * @property {number} [durationMs]
 * @property {boolean} isError
 * @property {number} updates
 * @property {{ added: number, removed: number }} [lines]
 */

/**
 * @typedef {Object} ActivitySnapshot
 * @property {ToolRun[]} running
 * @property {ToolRun[]} recent
 * @property {{ calls: number, errors: number, byTool: Record<string, number>, mcp: Record<string, { calls: number, errors: number }> }} tools
 * @property {{ files: number, added: number, removed: number, unknown: number }} files
 * @property {{ runs: number, startedAt?: number, settledAt?: number }} agent
 */

const RECENT_LIMIT = 40;
const FILE_TOOLS = /^(edit|write|multi_?edit|apply_?patch|str_replace)$/i;

function lineCount(text) {
  if (typeof text !== "string" || text.length === 0) return 0;
  let count = text.split("\n").length;
  if (text.endsWith("\n")) count -= 1;
  return Math.max(count, 0);
}

/**
 * Строки по аргументам инструмента. Это оценка «по тому, что просили записать»,
 * а не diff по диску: pi не отдаёт расширению список изменённых файлов, поэтому
 * для инструментов вроде bash честно возвращаем undefined («н/д»).
 * @param {any} args
 * @returns {{ added: number, removed: number } | undefined}
 */
export function countLines(args) {
  if (!args || typeof args !== "object") return undefined;

  // Текущая схема edit: edits: [{ oldText, newText }]; старые сессии — oldText/newText сверху.
  if (Array.isArray(args.edits)) {
    let added = 0;
    let removed = 0;
    for (const edit of args.edits) {
      if (!edit || typeof edit !== "object") continue;
      removed += lineCount(edit.oldText);
      added += lineCount(edit.newText);
    }
    return { added, removed };
  }
  if (typeof args.oldText === "string" && typeof args.newText === "string") {
    return { removed: lineCount(args.oldText), added: lineCount(args.newText) };
  }
  if (typeof args.old_string === "string" && typeof args.new_string === "string") {
    return { removed: lineCount(args.old_string), added: lineCount(args.new_string) };
  }
  if (typeof args.content === "string") {
    return { added: lineCount(args.content), removed: 0 };
  }
  return undefined;
}

/** @param {any} args */
function toolPath(args) {
  const candidates = [args?.path, args?.filePath, args?.file, args?.filename];
  for (const candidate of candidates) {
    if (typeof candidate === "string" && candidate.trim()) return candidate.trim();
  }
  return "";
}

/** @param {string} name */
function mcpServerOf(name) {
  // Имена MCP-инструментов в pi: mcp__<server>__<tool>
  if (!name.startsWith("mcp__")) return "";
  const rest = name.slice("mcp__".length);
  const cut = rest.indexOf("__");
  return cut > 0 ? rest.slice(0, cut) : rest;
}

export class ActivityStore {
  constructor() {
    /** @type {Map<string, ToolRun>} */
    this.running = new Map();
    /** @type {ToolRun[]} */
    this.recent = [];
    this.tools = { calls: 0, errors: 0, byTool: {}, mcp: {} };
    this.files = { files: 0, added: 0, removed: 0, unknown: 0 };
    /** @type {Set<string>} */
    this.filePaths = new Set();
    this.agent = { runs: 0, startedAt: undefined, settledAt: undefined };
  }

  reset() {
    this.running.clear();
    this.recent = [];
    this.tools = { calls: 0, errors: 0, byTool: {}, mcp: {} };
    this.files = { files: 0, added: 0, removed: 0, unknown: 0 };
    this.filePaths.clear();
    this.agent = { runs: 0, startedAt: undefined, settledAt: undefined };
  }

  agentStart() {
    this.agent.runs += 1;
    this.agent.startedAt = Date.now();
    this.agent.settledAt = undefined;
  }

  agentSettled() {
    this.agent.settledAt = Date.now();
  }

  /** @param {any} event */
  toolStart(event) {
    const id = String(event?.toolCallId ?? "");
    const name = String(event?.toolName ?? "?");
    if (!id) return;
    /** @type {ToolRun} */
    const run = {
      id,
      name,
      parentId: typeof event?.parentToolCallId === "string" ? event.parentToolCallId : undefined,
      startedAt: Date.now(),
      isError: false,
      updates: 0,
    };
    this.running.set(id, run);
    this.tools.calls += 1;
    this.tools.byTool[name] = (this.tools.byTool[name] || 0) + 1;
    const server = mcpServerOf(name);
    if (server) {
      const entry = this.tools.mcp[server] || { calls: 0, errors: 0 };
      entry.calls += 1;
      this.tools.mcp[server] = entry;
    }
  }

  /** @param {any} event */
  toolUpdate(event) {
    const run = this.running.get(String(event?.toolCallId ?? ""));
    if (run) run.updates += 1;
  }

  /** @param {any} event */
  toolEnd(event) {
    const id = String(event?.toolCallId ?? "");
    const name = String(event?.toolName ?? "");
    const run = this.running.get(id);
    if (run) this.running.delete(id);

    /** @type {ToolRun} */
    const finished = run ?? {
      id,
      name: name || "?",
      startedAt: Date.now(),
      isError: false,
      updates: 0,
    };
    finished.endedAt = Date.now();
    if (typeof event?.durationMs === "number") {
      finished.durationMs = event.durationMs;
    } else if (finished.startedAt) {
      finished.durationMs = finished.endedAt - finished.startedAt;
    }
    finished.isError = event?.isError === true;

    if (finished.isError) {
      this.tools.errors += 1;
      const server = mcpServerOf(finished.name);
      if (server) {
        const entry = this.tools.mcp[server] || { calls: 0, errors: 0 };
        entry.errors += 1;
        this.tools.mcp[server] = entry;
      }
    }

    if (FILE_TOOLS.test(finished.name)) {
      const file = toolPath(event?.args);
      if (file && !this.filePaths.has(file)) {
        this.filePaths.add(file);
        this.files.files += 1;
      }
      const lines = countLines(event?.args);
      if (lines) {
        finished.lines = lines;
        this.files.added += lines.added;
        this.files.removed += lines.removed;
      } else {
        this.files.unknown += 1;
      }
    }

    this.recent.unshift(finished);
    if (this.recent.length > RECENT_LIMIT) this.recent.length = RECENT_LIMIT;
  }

  /** @returns {ActivitySnapshot} */
  snapshot() {
    return {
      running: [...this.running.values()],
      recent: [...this.recent],
      tools: { ...this.tools, byTool: { ...this.tools.byTool }, mcp: { ...this.tools.mcp } },
      files: { ...this.files },
      agent: { ...this.agent },
    };
  }
}
