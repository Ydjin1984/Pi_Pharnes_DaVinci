#!/usr/bin/env bash
# pi-self-update.sh — обновление pi и сборки Pi Pharnes DaVinci (команда "pi update").
# Вызывается самим pi через selfUpdateCommand; можно и вручную.
set -euo pipefail

SPEC="${1:-@earendil-works/pi-coding-agent@latest}"
VERSION="${2:-}"
SKIP_NPM=0
for a in "$@"; do [ "$a" = "--skip-npm" ] && SKIP_NPM=1; done
REPO="Ydjin1984/Pi_Pharnes_DaVinci"
BRANCH="main"
AGENT_DIR="${PI_AGENT_DIR:-$HOME/.pi/agent}"

echo ""
echo "  Pi Pharnes DaVinci — обновление"
[ -n "$VERSION" ] && echo "  версия: $VERSION"

# 1. pi
echo ""
echo "== 1. pi =="
if [ "$SKIP_NPM" -eq 1 ]; then
  echo "   OK  пропущено (--skip-npm)"
else
  if ! command -v npm >/dev/null 2>&1; then
    echo "   !   npm не найден: установите Node.js 22.19+ с https://nodejs.org" >&2
    exit 1
  fi
  npm install -g "$SPEC"
  echo "   OK  пакет pi обновлён"
fi

# проверка целостности: npm пишет пакет пофайлово
CHECK="$AGENT_DIR/scripts/check-integrity.mjs"
if [ -f "$CHECK" ]; then
  STATUS=0
  node "$CHECK" || STATUS=$?
  if [ "$STATUS" -ne 0 ] && [ "$SKIP_NPM" -eq 0 ]; then
    echo "   !   пакет pi неполный — повторяю установку"
    npm install -g "$SPEC" || true
    STATUS=0
    node "$CHECK" || STATUS=$?
  fi
  if [ "$STATUS" -ne 0 ]; then
    echo "   !   пакет pi неполный: выполните npm install -g $SPEC --force" >&2
  fi
fi

# 2. русский интерфейс
echo ""
echo "== 2. Русский интерфейс =="
RU="$AGENT_DIR/scripts/pi-ru-commands.mjs"
if [ -f "$RU" ]; then
  if node "$RU"; then
    echo "   OK  меню по / переведено"
  else
    echo "   !   русификация меню не применилась — запустите вручную: node \"$RU\"" >&2
  fi
else
  echo "   !   не найден $RU" >&2
fi
RU_UI="$AGENT_DIR/scripts/pi-ru-ui.mjs"
if [ -f "$RU_UI" ]; then
  if node "$RU_UI"; then
    echo "   OK  интерфейс переведён, в шапке — версия сборки"
  else
    echo "   !   русификация интерфейса не применилась — запустите вручную: node \"$RU_UI\"" >&2
  fi
else
  echo "   !   не найден $RU_UI — интерфейс останется английским" >&2
fi

# 3. расширения: веб-поиск и браузер через CDP
echo ""
echo "== 3. Расширения (веб-поиск, браузер) =="
for NAME in websearch.ts browser-cdp.ts; do
  DST="$AGENT_DIR/extensions/$NAME"
  URL="https://raw.githubusercontent.com/$REPO/$BRANCH/payload/extensions/$NAME"
  TMP="$(mktemp)"
  if curl -fsSL "$URL" -o "$TMP" && [ "$(wc -c < "$TMP")" -gt 1000 ]; then
    if [ -f "$DST" ] && cmp -s "$DST" "$TMP"; then
      echo "   OK  $NAME уже актуален"
    else
      mkdir -p "$(dirname "$DST")"
      if [ -f "$DST" ]; then
        STAMP="$(date +%Y%m%d-%H%M%S)"
        cp "$DST" "$DST.bak-$STAMP"
        echo "       старый файл: $NAME.bak-$STAMP"
      fi
      cp "$TMP" "$DST"
      echo "   OK  $NAME обновлён"
    fi
  else
    echo "   !   не удалось обновить $NAME — оставлен текущий файл" >&2
  fi
  rm -f "$TMP"
done

# 3c. оформление интерфейса (ui-pro) — каталог из трёх файлов
echo ""
echo "== 3c. Оформление интерфейса =="
for NAME in index.ts lib.mjs package.json; do
  DST="$AGENT_DIR/extensions/ui-pro/$NAME"
  URL="https://raw.githubusercontent.com/$REPO/$BRANCH/payload/extensions/ui-pro/$NAME"
  TMP="$(mktemp)"
  if curl -fsSL "$URL" -o "$TMP" && [ "$(wc -c < "$TMP")" -gt 200 ]; then
    if [ -f "$DST" ] && cmp -s "$DST" "$TMP"; then
      echo "   OK  ui-pro/$NAME уже актуален"
    else
      mkdir -p "$(dirname "$DST")"
      cp "$TMP" "$DST"
      echo "   OK  ui-pro/$NAME обновлён"
    fi
  else
    echo "   !   не удалось обновить ui-pro/$NAME — оставлен текущий файл" >&2
  fi
  rm -f "$TMP"
done

# skills-lazy.mjs — раскладка навыков
SL_DST="$AGENT_DIR/scripts/skills-lazy.mjs"
SL_URL="https://raw.githubusercontent.com/$REPO/$BRANCH/payload/scripts/skills-lazy.mjs"
SL_TMP="$(mktemp)"
if curl -fsSL "$SL_URL" -o "$SL_TMP" && [ "$(wc -c < "$SL_TMP")" -gt 1000 ]; then
  if [ -f "$SL_DST" ] && cmp -s "$SL_DST" "$SL_TMP"; then
    echo "   OK  skills-lazy.mjs уже актуален"
  else
    mkdir -p "$(dirname "$SL_DST")"
    cp "$SL_TMP" "$SL_DST"
    echo "   OK  skills-lazy.mjs обновлён"
  fi
else
  echo "   !   не удалось обновить skills-lazy.mjs" >&2
fi
rm -f "$SL_TMP"

echo ""
echo "== 4. Управление компьютером =="
echo "   OK  пропущено (только Windows)"

echo ""
echo "  Готово. Перезапустите pi."
echo ""
