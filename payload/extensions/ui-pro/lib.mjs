// ui-pro/lib.mjs — чистая арифметика оформления, без зависимостей от pi.
//
// Здесь только строки и числа: сборка строки состояния, полоса контекста,
// анимация имени модели. Всё это тестируется обычным node (tests/ui-pro/run.mjs),
// поэтому функции не знают ни про theme, ни про ANSI — цвета им передают.

/** Компактный счётчик токенов — так же, как в штатном футере pi. */
export function formatTokens(count) {
  const n = Number(count) || 0;
  if (n < 1000) return String(n);
  if (n < 10000) return (n / 1000).toFixed(1) + "k";
  if (n < 1000000) return Math.round(n / 1000) + "k";
  if (n < 10000000) return (n / 1000000).toFixed(1) + "M";
  return Math.round(n / 1000000) + "M";
}

/** Пороговая окраска: до 70% — норма, до 90% — предупреждение, дальше — ошибка. */
export function contextLevel(percent) {
  if (percent === null || percent === undefined || !Number.isFinite(percent)) return "idle";
  if (percent > 90) return "danger";
  if (percent > 70) return "warn";
  return "ok";
}

/** Подпись в центре полосы: «17.2% / 262k». Ширину окна сокращаем как токены. */
export function contextLabel(percent, contextWindow) {
  const windowText = formatTokens(contextWindow);
  if (percent === null || percent === undefined || !Number.isFinite(percent)) return "? / " + windowText;
  return percent.toFixed(1) + "% / " + windowText;
}

/**
 * Раскладка полосы: массив клеток с видом (fill/empty/label).
 * Подпись ставится по центру и затирает клетки под собой.
 */
export function barLayout(options) {
  const opts = options || {};
  const width = Math.max(1, Math.floor(opts.width || 0));
  const percent = opts.percent;
  const known = percent !== null && percent !== undefined && Number.isFinite(percent);
  const ratio = known ? Math.min(1, Math.max(0, percent / 100)) : 0;
  const filled = known ? Math.round(ratio * width) : 0;

  const cells = [];
  for (let i = 0; i < width; i++) {
    cells.push({ ch: i < filled ? "\u2588" : "\u2591", kind: i < filled ? "fill" : "empty" });
  }

  const text = String(opts.label === undefined ? "" : opts.label);
  const room = Math.max(0, width - 2);
  let shown = text.length > room ? text.slice(0, room) : text;
  // Пробелы по краям отделяют число от «дорожки»: ░░░ 17.2% / 262k ░░░
  if (shown && shown.length + 2 <= room) shown = " " + shown + " ";
  if (shown) {
    const start = Math.max(0, Math.floor((width - shown.length) / 2));
    for (let i = 0; i < shown.length && start + i < width; i++) {
      cells[start + i] = { ch: shown[i], kind: "label" };
    }
  }

  return { width: width, filled: filled, cells: cells };
}

/** Полоса в виде строки без цветов (для тестов и для расчёта ширины). */
export function barText(layout) {
  return layout.cells.map(function (cell) { return cell.ch; }).join("");
}

/**
 * Раскраска полосы: одинаковые соседние клетки красим одной строкой,
 * чтобы не плодить ANSI-последовательностей на каждую позицию.
 * painters = { fill: fn, empty: fn, label: fn }.
 */
export function renderBar(layout, painters) {
  let out = "";
  let current = null;
  let buffer = "";
  const flush = function () {
    if (!buffer) return;
    const paint = painters[current];
    out += typeof paint === "function" ? paint(buffer) : buffer;
    buffer = "";
  };
  for (const cell of layout.cells) {
    if (cell.kind !== current) {
      flush();
      current = cell.kind;
    }
    buffer += cell.ch;
  }
  flush();
  return out;
}

/**
 * Имя модели, у которого цвета «бегут» справа налево: фаза увеличивается —
 * каждая буква переходит к следующему цвету, и полоса оттенков смещается влево.
 * painters — массив функций раскраски, порядок задаёт последовательность цветов.
 */
export function animateName(name, phase, painters) {
  const chars = Array.from(String(name || ""));
  const count = painters.length;
  if (count === 0) return chars.join("");
  const step = ((Math.floor(phase) % count) + count) % count;
  let out = "";
  for (let i = 0; i < chars.length; i++) {
    const colorIndex = (step + (chars.length - 1 - i)) % count;
    out += painters[colorIndex](chars[i]);
  }
  return out;
}

/**
 * Строка состояния: слева — статистика, справа — полоса и имя модели.
 * measure/truncate передаются снаружи (visibleWidth/truncateToWidth из pi-tui),
 * потому что ANSI-последовательности не считаются по длине строки.
 */
export function composeColumn(left, right, width, measure, truncate, gap) {
  const spacing = typeof gap === "number" ? gap : 2;
  const leftWidth = measure(left);
  const rightWidth = measure(right);

  if (rightWidth >= width) return truncate(right, width);
  if (leftWidth + rightWidth + spacing <= width) {
    return left + " ".repeat(width - leftWidth - rightWidth) + right;
  }

  const leftRoom = width - rightWidth - spacing;
  if (leftRoom > 0) {
    const cutLeft = truncate(left, leftRoom);
    const pad = Math.max(spacing, width - measure(cutLeft) - rightWidth);
    return cutLeft + " ".repeat(pad) + right;
  }
  return truncate(left, width);
}

/** Сколько клеток можно отдать полосе при такой ширине строки. */
export function barWidthFor(available, options) {
  const opts = options || {};
  const min = opts.min === undefined ? 14 : opts.min;
  const max = opts.max === undefined ? 34 : opts.max;
  if (!Number.isFinite(available) || available < min) return 0;
  return Math.min(max, Math.floor(available));
}
