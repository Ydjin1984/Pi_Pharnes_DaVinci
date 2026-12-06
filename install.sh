#!/usr/bin/env bash
# Pi Pharnes DaVinci — установка pi с русским меню и веб-поиском.
# Использование:
#   curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
#   или: bash install.sh
set -euo pipefail

REPO="Ydjin1984/Pi_Pharnes_DaVinci"
BRANCH="main"
AGENT_DIR="${PI_AGENT_DIR:-$HOME/.pi/agent}"
DRY_RUN="${PI_SETUP_DRYRUN:-0}"

cyan()  { printf '\033[36m%s\033[0m\n' "$1"; }
green() { printf '\033[32m%s\033[0m\n' "$1"; }
yellow(){ printf '\033[33m%s\033[0m\n' "$1"; }
gray()  { printf '\033[90m%s\033[0m\n' "$1"; }
step()  { printf '\n'; cyan "== $1. $2"; }

printf '\n\033[35m  Pi Pharnes DaVinci\033[0m\n'
gray '  pi + веб-поиск + русское меню'

# --- 1. Node.js -------------------------------------------------------------
step 1 'Проверка Node.js'
if ! command -v node >/dev/null 2>&1; then
  echo "Ошибка: Node.js не найден. Установите Node.js 22.19+ с https://nodejs.org" >&2
  exit 1
fi
NODE_VERSION="$(node --version)"
NODE_MAJOR="$(printf '%s' "$NODE_VERSION" | sed 's/^v//' | cut -d. -f1)"
if [ "$NODE_MAJOR" -lt 22 ]; then
  yellow "   !   Node.js $NODE_VERSION старше 22 — pi может не запуститься"
else
  green "   OK  Node.js $NODE_VERSION"
fi

# --- 2. pi ------------------------------------------------------------------
step 2 'Установка pi'
if command -v pi >/dev/null 2>&1; then
  green "   OK  pi уже установлен ($(pi --version 2>/dev/null | head -n1))"
else
  if [ "$DRY_RUN" = "1" ]; then
    printf '   [dry-run] npm install -g @earendil-works/pi-coding-agent\n'
  else
    npm install -g '@earendil-works/pi-coding-agent'
    green '   OK  pi установлен'
  fi
fi

# --- 3. Исходники -----------------------------------------------------------
step 3 'Исходники'
SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)"
fi

if [ -n "$SCRIPT_DIR" ] && [ -d "$SCRIPT_DIR/payload" ]; then
  SRC="$SCRIPT_DIR"
  green "   OK  локальные файлы: $SRC"
elif [ "$DRY_RUN" = "1" ]; then
  printf '   [dry-run] скачать https://github.com/%s/archive/refs/heads/%s.tar.gz\n' "$REPO" "$BRANCH"
  SRC=""
else
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  gray '       скачиваю архив с GitHub...'
  curl -fsSL "https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz" | tar xz -C "$TMP"
  SRC="$(find "$TMP" -maxdepth 1 -mindepth 1 -type d | head -n1)"
  green '   OK  архив распакован'
fi

if [ "$DRY_RUN" = "1" ] && [ -z "$SRC" ]; then
  step 4 'Расширение веб-поиска'
  printf '   [dry-run] скопировать payload/extensions/websearch.ts в %s/extensions/\n' "$AGENT_DIR"
  step 5 'Русское меню'
  printf '   [dry-run] node %s/tools/pi-ru-commands.mjs\n' "$AGENT_DIR"
  printf '\nРежим dry-run: ничего не изменено.\n'
  exit 0
fi

# --- 4. Расширение веб-поиска ------------------------------------------------
step 4 'Расширение веб-поиска'
mkdir -p "$AGENT_DIR/extensions"
if [ -f "$AGENT_DIR/extensions/websearch.ts" ] && cmp -s "$SRC/payload/extensions/websearch.ts" "$AGENT_DIR/extensions/websearch.ts"; then
  green '   OK  websearch.ts уже установлен (без изменений)'
elif [ "$DRY_RUN" = "1" ]; then
  printf '   [dry-run] скопировать %s/payload/extensions/websearch.ts -> %s/extensions/websearch.ts\n' "$SRC" "$AGENT_DIR"
else
  if [ -f "$AGENT_DIR/extensions/websearch.ts" ]; then
    cp "$AGENT_DIR/extensions/websearch.ts" "$AGENT_DIR/extensions/websearch.ts.bak-$(date +%Y%m%d-%H%M%S)"
    gray '       старый файл сохранён рядом (.bak-дата)'
  fi
  cp "$SRC/payload/extensions/websearch.ts" "$AGENT_DIR/extensions/websearch.ts"
  green '   OK  websearch.ts установлен'
fi

# --- 5. Русское меню ---------------------------------------------------------
step 5 'Русское меню команд'
mkdir -p "$AGENT_DIR/tools"
if [ "$DRY_RUN" = "1" ]; then
  printf '   [dry-run] node %s/tools/pi-ru-commands.mjs\n' "$AGENT_DIR"
else
  cp "$SRC/payload/tools/pi-ru-commands.mjs" "$AGENT_DIR/tools/pi-ru-commands.mjs"
  if node "$AGENT_DIR/tools/pi-ru-commands.mjs"; then
    green '   OK  меню по / переведено'
  else
    yellow '   !   русификация не применилась — меню останется английским'
    gray "       запустите вручную: node $AGENT_DIR/tools/pi-ru-commands.mjs"
  fi
fi

# --- 6. Проверка -------------------------------------------------------------
step 6 'Проверка'
if command -v pi >/dev/null 2>&1; then
  green "   OK  pi $(pi --version 2>/dev/null | head -n1)"
else
  yellow '   !   pi не найден в PATH — откройте новый терминал'
fi

printf '\n\033[32m  Готово!\033[0m\n'
printf '  Запустите: pi\n'
gray '  В pi нажмите "/" — меню на русском.'
printf '\n'
