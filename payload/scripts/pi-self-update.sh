#!/usr/bin/env bash
# pi-self-update.sh — обновление pi и сборки Pi Pharnes DaVinci.
#
# Схема в два слоя:
#   слой 0 — официальный pi. Управляемую установку (pi 1.9+, ~/.pi/agent/install)
#            обновляет сам pi командой `pi update`; старую npm-установку
#            обновляем через npm install -g.
#   слой 1 — наша надстройка: русское меню и интерфейс, расширения, скрипты,
#            навыки. Накатывается поверх активного pi (pi-overlay-sync.mjs).
#
# Вызывается самим pi через selfUpdateCommand (только npm-установка),
# командой /build update внутри pi, либо вручную.
# Флаги: --skip-npm (только надстройка).
set -euo pipefail

SPEC="${1:-@earendil-works/pi-coding-agent@latest}"
VERSION="${2:-}"
SKIP_NPM=0
for a in "$@"; do [ "$a" = "--skip-npm" ] && SKIP_NPM=1; done
REPO="Ydjin1984/Pi_Pharnes_DaVinci"
BRANCH="main"
AGENT_DIR="${PI_AGENT_DIR:-$HOME/.pi/agent}"
SCRIPTS_DIR="$AGENT_DIR/scripts"
MANAGED_ROOT="${PI_MANAGED_INSTALL_ROOT:-$AGENT_DIR/install}"
RAW="https://raw.githubusercontent.com/$REPO/$BRANCH"

ok()   { echo "   OK  $1"; }
warn() { echo "   !   $1" >&2; }
note() { echo "       $1"; }

# Версия управляемой установки pi (пусто, если её нет).
managed_pi_version() {
  [ -f "$MANAGED_ROOT/managed-install.json" ] || return 0
  grep -q '"kind": *"pi-managed-install"' "$MANAGED_ROOT/managed-install.json" 2>/dev/null || return 0
  local pkg="node_modules/@earendil-works/pi-coding-agent/package.json"
  local v=""
  if [ -f "$MANAGED_ROOT/current-version" ]; then
    v="$(tr -d '[:space:]' < "$MANAGED_ROOT/current-version")"
    if [ -n "$v" ] && [ -f "$MANAGED_ROOT/releases/$v/$pkg" ]; then
      printf '%s' "$v"
      return 0
    fi
  fi
  local d
  for d in $(ls -1 "$MANAGED_ROOT/releases" 2>/dev/null | sort -Vr); do
    if [ -f "$MANAGED_ROOT/releases/$d/$pkg" ]; then printf '%s' "$d"; return 0; fi
  done
}

npm_pi_version() {
  local root
  root="$(npm root -g 2>/dev/null || true)"
  [ -n "$root" ] || return 0
  [ -f "$root/@earendil-works/pi-coding-agent/package.json" ] || return 0
  node -e 'console.log(require(process.argv[1]).version)' "$root/@earendil-works/pi-coding-agent/package.json" 2>/dev/null || true
}

# Обновляет один файл сборки из репозитория. $1 — путь в репозитории, $2 — куда.
fetch_to() {
  local rel="$1" dst="$2" minsize="${3:-300}"
  local tmp
  tmp="$(mktemp)"
  if curl -fsSL "$RAW/$rel?t=$(date +%s)" -o "$tmp" && [ "$(wc -c < "$tmp")" -gt "$minsize" ]; then
    if [ -f "$dst" ] && cmp -s "$dst" "$tmp"; then
      ok "$(basename "$dst") уже актуален"
    else
      mkdir -p "$(dirname "$dst")"
      cp "$tmp" "$dst"
      ok "$(basename "$dst") обновлён"
    fi
  else
    warn "не удалось обновить $rel — оставлена текущая версия"
  fi
  rm -f "$tmp"
}

echo ""
echo "  Pi Pharnes DaVinci — обновление"
[ -n "$VERSION" ] && echo "  версия pi: $VERSION"

# --- 1. Официальный pi ------------------------------------------------------
echo ""
echo "== 1. Официальный pi =="
MANAGED_VERSION="$(managed_pi_version)"
if [ -n "$MANAGED_VERSION" ]; then
  ok "управляемая установка pi $MANAGED_VERSION — обновляется командой pi update"
  note "официальный pi обновляет сам себя; наша сборка его файлы не подменяет"
elif [ "$SKIP_NPM" -eq 1 ]; then
  ok "пропущено (--skip-npm)"
else
  if ! command -v npm >/dev/null 2>&1; then
    warn "npm не найден: установите Node.js 22.19+ с https://nodejs.org"
    exit 1
  fi
  NPM_VERSION="$(npm_pi_version || true)"
  [ -n "$NPM_VERSION" ] && note "npm-установка pi $NPM_VERSION"
  npm install -g "$SPEC"
  ok "пакет pi обновлён"
fi

# Целостность активного экземпляра pi.
CHECK="$SCRIPTS_DIR/check-integrity.mjs"
if [ -f "$CHECK" ]; then
  STATUS=0
  node "$CHECK" || STATUS=$?
  if [ "$STATUS" -ne 0 ] && [ "$SKIP_NPM" -eq 0 ] && [ -z "$MANAGED_VERSION" ]; then
    warn "пакет pi неполный — повторяю установку"
    npm install -g "$SPEC" || true
    STATUS=0
    node "$CHECK" || STATUS=$?
  fi
  if [ "$STATUS" -ne 0 ]; then
    if [ -n "$MANAGED_VERSION" ]; then
      warn "пакет pi неполный: переустановите его официальным установщиком с https://pi.dev"
    else
      warn "пакет pi неполный: выполните npm install -g $SPEC --force"
    fi
  fi
fi

# --- 2. Инструменты сборки --------------------------------------------------
# Сначала обновляем свои скрипты, потом ими накатываем надстройку.
echo ""
echo "== 2. Инструменты сборки =="
mkdir -p "$SCRIPTS_DIR"
for NAME in pi-layout.mjs pi-ru-commands.mjs pi-ru-ui.mjs pi-overlay-sync.mjs check-integrity.mjs; do
  fetch_to "payload/scripts/$NAME" "$SCRIPTS_DIR/$NAME" 200
done
fetch_to "payload/scripts/ru-ui.json" "$SCRIPTS_DIR/ru-ui.json" 1000

# --- 3. Надстройка: меню и интерфейс ---------------------------------------
echo ""
echo "== 3. Надстройка: меню и интерфейс =="
OVERLAY="$SCRIPTS_DIR/pi-overlay-sync.mjs"
if [ -f "$OVERLAY" ]; then
  if node "$OVERLAY" --force; then
    ok "надстройка накатана поверх pi"
  else
    warn "надстройка не накаталась — запустите вручную: node \"$OVERLAY\" --force"
  fi
elif [ -f "$SCRIPTS_DIR/pi-ru-commands.mjs" ]; then
  if node "$SCRIPTS_DIR/pi-ru-commands.mjs"; then
    ok "меню по / переведено"
  else
    warn "русификация не применилась — запустите вручную: node \"$SCRIPTS_DIR/pi-ru-commands.mjs\""
  fi
else
  warn "не найден $SCRIPTS_DIR/pi-ru-commands.mjs"
fi

# --- 4. Расширения: веб-поиск и браузер через CDP --------------------------
echo ""
echo "== 4. Расширения (веб-поиск, браузер) =="
for NAME in websearch.ts browser-cdp.ts; do
  DST="$AGENT_DIR/extensions/$NAME"
  TMP="$(mktemp)"
  if curl -fsSL "$RAW/payload/extensions/$NAME" -o "$TMP" && [ "$(wc -c < "$TMP")" -gt 1000 ]; then
    if [ -f "$DST" ] && cmp -s "$DST" "$TMP"; then
      ok "$NAME уже актуален"
    else
      mkdir -p "$(dirname "$DST")"
      if [ -f "$DST" ]; then
        STAMP="$(date +%Y%m%d-%H%M%S)"
        cp "$DST" "$DST.bak-$STAMP"
        note "старый файл: $NAME.bak-$STAMP"
      fi
      cp "$TMP" "$DST"
      ok "$NAME обновлён"
    fi
  else
    warn "не удалось обновить $NAME — оставлен текущий файл"
  fi
  rm -f "$TMP"
done

# --- 5. Оформление интерфейса (ui-pro) -------------------------------------
echo ""
echo "== 5. Оформление интерфейса =="
for NAME in index.ts lib.mjs package.json activity.mjs panel.ts; do
  fetch_to "payload/extensions/ui-pro/$NAME" "$AGENT_DIR/extensions/ui-pro/$NAME" 200
done

# --- 6. Раскладка навыков ---------------------------------------------------
echo ""
echo "== 6. Раскладка навыков =="
fetch_to "payload/scripts/skills-lazy.mjs" "$SCRIPTS_DIR/skills-lazy.mjs" 1000

echo ""
echo "== 7. Управление компьютером =="
ok "пропущено (только Windows)"

echo ""
echo "  Готово. Перезапустите pi."
echo ""
