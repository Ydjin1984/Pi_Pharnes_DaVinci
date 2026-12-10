#!/usr/bin/env bash
# Pi Pharnes DaVinci — установка в два слоя: официальный pi + наша надстройка
# (русское меню и интерфейс, веб-поиск, браузер, Context7, управление компьютером).
#   curl -fsSL https://raw.githubusercontent.com/Ydjin1984/Pi_Pharnes_DaVinci/main/install.sh | bash
# После установки команда pi работает СРАЗУ в том же терминале: кроме строки PATH
# в профиле установщик кладёт симлинк в каталог, который уже есть в PATH
# (~/.local/bin), — шелл не умеет обновлять PATH открытого окна сам.
# Флаги: --force, --skip-pi, --no-config, --no-hook, --dry-run
set -euo pipefail

REPO="Ydjin1984/Pi_Pharnes_DaVinci"
BRANCH="main"

FORCE=0; SKIP_PI=0; NO_CONFIG=0; NO_HOOK=0; DRYRUN=0
for arg in "$@"; do
  case "$arg" in
    --force|-f) FORCE=1 ;;
    --skip-pi)  SKIP_PI=1 ;;
    --no-config) NO_CONFIG=1 ;;
    --no-hook)   NO_HOOK=1 ;;
    --dry-run)   DRYRUN=1 ;;
    -h|--help)   sed -n '2,4p' "$0"; exit 0 ;;
    *) echo "Неизвестный аргумент: $arg" >&2; exit 2 ;;
  esac
done

step() { echo ""; echo "== $1. $2"; }
ok()   { echo "   OK  $1"; }
warn() { echo "   !   $1" >&2; }
note() { echo "       $1"; }
dry()  { echo "   [dry-run] $1"; }

AGENT_DIR="${PI_AGENT_DIR:-$HOME/.pi/agent}"
EXT_DIR="$AGENT_DIR/extensions"
SCRIPTS_DIR="$AGENT_DIR/scripts"
MANAGED_ROOT="${PI_MANAGED_INSTALL_ROOT:-$AGENT_DIR/install}"

# --- Раскладка установки pi ------------------------------------------------
# pi 1.9+ официальный установщик ставит «управляемо»:
#   ~/.pi/agent/install/releases/<версия>  — сам релиз
#   ~/.pi/agent/install/current-version    — активная версия
#   ~/.pi/agent/bin/pi                     — команда pi
# Старая установка — глобальный npm-пакет. Те же правила — в pi-layout.mjs.
managed_pi_version() {
  [ -f "$MANAGED_ROOT/managed-install.json" ] || return 0
  grep -q '"kind": *"pi-managed-install"' "$MANAGED_ROOT/managed-install.json" 2>/dev/null || return 0
  local pkg="node_modules/@earendil-works/pi-coding-agent/package.json"
  local v=""
  if [ -f "$MANAGED_ROOT/current-version" ]; then
    v="$(tr -d '[:space:]' < "$MANAGED_ROOT/current-version")"
    if [ -n "$v" ] && [ -f "$MANAGED_ROOT/releases/$v/$pkg" ]; then
      printf '%s' "$v"; return 0
    fi
  fi
  local d
  for d in $(ls -1 "$MANAGED_ROOT/releases" 2>/dev/null | sort -Vr); do
    if [ -f "$MANAGED_ROOT/releases/$d/$pkg" ]; then printf '%s' "$d"; return 0; fi
  done
}

# Версия pi из глобального npm-пакета (пусто, если его нет).
npm_pi_version() {
  local root
  root="$(npm root -g 2>/dev/null || true)"
  [ -n "$root" ] || return 0
  [ -f "$root/@earendil-works/pi-coding-agent/package.json" ] || return 0
  node -e 'console.log(require(process.argv[1]).version)' \
    "$root/@earendil-works/pi-coding-agent/package.json" 2>/dev/null || true
}

# Каталог глобального npm-пакета pi (пусто, если его нет).
npm_pi_dir() {
  local root
  root="$(npm root -g 2>/dev/null || true)"
  [ -n "$root" ] || return 0
  [ -d "$root/@earendil-works/pi-coding-agent" ] || return 0
  printf '%s' "$root/@earendil-works/pi-coding-agent"
}

# Официальный установщик pi. Запускаем без управляющего терминала, чтобы он не
# задавал вопросов и — главное — не запускал pi в конце: иначе наша установка
# оказалась бы внутри интерактивной сессии pi. В отдельной сессии (setsid)
# установщик берёт действие по умолчанию: install / migrate / reinstall.
run_official_pi_installer() {
  local code=0
  if [ -n "$(npm_pi_version)" ]; then
    note "найден npm-пакет pi — попрошу официальный установщик перевести его на управляемую установку"
    export PI_LEGACY_NPM_MIGRATION=1
  fi
  note "запускаю официальный установщик pi.dev (без вопросов: установка/миграция/обновление)"

  if command -v setsid >/dev/null 2>&1 && setsid -w true >/dev/null 2>&1; then
    setsid -w sh -c 'curl -fsSL https://pi.dev/install.sh | sh' || code=$?
  elif command -v setsid >/dev/null 2>&1; then
    setsid sh -c 'curl -fsSL https://pi.dev/install.sh | sh' || code=$?
  else
    # setsid есть не везде (macOS). Тогда официальный установщик может задать
    # вопрос — по умолчанию достаточно нажать Enter.
    note "setsid не найден — официальный установщик может задать вопросы; по умолчанию жмите Enter"
    sh -c 'curl -fsSL https://pi.dev/install.sh | sh' </dev/null || code=$?
  fi

  unset PI_LEGACY_NPM_MIGRATION
  if [ "$code" -eq 0 ]; then
    ok "официальный установщик отработал"
    return 0
  fi
  warn "официальный установщик не отработал (код $code)"
  return 1
}

echo ""
echo "  Pi Pharnes DaVinci"
echo "  pi + веб-поиск + Context7 + русское меню"

# --- 1. Node.js -----------------------------------------------------------
step 1 "Проверка Node.js"
if ! command -v node >/dev/null 2>&1; then
  warn "Node.js не найден — pi без него не работает."
  note "Поставьте Node.js 22 (LTS). Через nvm:"
  note '  curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash'
  note '  exec $SHELL -l && nvm install 22'
  note "Или из NodeSource (Debian/Ubuntu):"
  note '  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash - && sudo apt install -y nodejs'
  exit 1
fi
NODE_VERSION="$(node --version)"
NODE_MAJOR="${NODE_VERSION#v}"; NODE_MAJOR="${NODE_MAJOR%%.*}"
NODE_MINOR="${NODE_VERSION#v}"; NODE_MINOR="${NODE_MINOR#*.}"; NODE_MINOR="${NODE_MINOR%%.*}"
if [ "$NODE_MAJOR" -lt 22 ] || { [ "$NODE_MAJOR" -eq 22 ] && [ "$NODE_MINOR" -lt 19 ]; }; then
  warn "Node.js $NODE_VERSION старее 22.19 — на нём pi 1.9 не работает."
  note "Останавливаюсь: иначе получится старый pi, который наша сборка не переводит."
  note "Обновите Node:"
  note '  nvm install 22 && nvm use 22 && nvm alias default 22'
  note "или системно:"
  note '  curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash - && sudo apt install -y nodejs'
  note "Затем переключите СВОЙ терминал на Node 22 и запустите установщик снова:"
  note '  nvm use 22 && node -v'
  note "Важно: nvm use внутри отдельного скрипта (bash -s, bash -c) действует"
  note "только там. В интерактивном терминале нужно выполнить nvm use 22 ещё раз"
  note "или открыть новый терминал — alias default уже указывает на 22."
  if [ "$SKIP_PI" -eq 1 ]; then
    note "продолжаю без установки pi, потому что указан --skip-pi"
  else
    exit 1
  fi
else
  ok "Node.js $NODE_VERSION"
fi

# --- 2. pi ----------------------------------------------------------------
step 2 "Официальный pi"
MANAGED_VERSION="$(managed_pi_version)"
if [ "$SKIP_PI" -eq 1 ]; then
  ok "пропущено (--skip-pi)"
elif [ -n "$MANAGED_VERSION" ]; then
  ok "управляемая установка pi $MANAGED_VERSION"
  if [ "$FORCE" -eq 1 ]; then
    if [ "$DRYRUN" -eq 1 ]; then
      dry "переустановить официальный pi (официальный установщик, reinstall)"
    else
      run_official_pi_installer || warn "продолжаю с текущей версией pi"
    fi
  else
    note "официальный pi обновляется командой: pi update (сам pi, без нашей сборки)"
  fi
elif [ "$DRYRUN" -eq 1 ]; then
  if command -v pi >/dev/null 2>&1; then
    dry "официальный установщик pi.dev: перевести npm-установку на управляемую"
  else
    dry "официальный установщик pi.dev: install (pi не найден)"
  fi
else
  run_official_pi_installer || {
    warn "ставлю npm-пакет как резервный вариант"
    npm install -g "@earendil-works/pi-coding-agent"
    ok "pi установлен через npm"
    # npm на старом Node ставит древнюю версию pi — у неё другая раскладка,
    # и наша надстройка к ней не применится. Честно предупреждаем сразу.
    NPM_PI_DIR="$(npm_pi_dir)"
    if [ -n "$NPM_PI_DIR" ] && [ ! -d "$NPM_PI_DIR/dist/bundle/chunks" ]; then
      warn "установилась старая версия pi ($(npm_pi_version)): в ней нет dist/bundle/chunks."
      note "Это след старого Node.js. Обновите Node до 22.19+ и повторите установку:"
      note "  nvm install 22 && nvm use 22 && nvm alias default 22"
    fi
  }
fi

# Команда pi живёт в ~/.pi/agent/bin; в текущей сессии этого каталога в PATH
# может ещё не быть — добавляем, иначе следующие шаги не увидят pi.
PI_BIN_DIR="$AGENT_DIR/bin"
if [ -d "$PI_BIN_DIR" ]; then
  case ":$PATH:" in
    *":$PI_BIN_DIR:"*) ;;
    *) export PATH="$PI_BIN_DIR:$PATH" ;;
  esac
fi

# --- Команда pi должна работать СРАЗУ после установки -----------------------
# POSIX-шелл тоже не передаёт изменённый PATH обратно в открытое окно: команда
# «curl … | bash» выполняется отдельным процессом, и её export PATH на ваш
# терминал не влияет. Поэтому кладём симлинк в каталог, который в PATH уже
# есть (обычно ~/.local/bin) — именно его увидит текущее окно, без перезапуска.
# В профиль при этом всё равно пишется строка PATH: она нужна новым терминалам.
# >>> pi-path-functions >>> (маркеры нужны tests/install/path-linux.sh)
PI_SHIM=""

ensure_pi_symlink() {
  local launcher="$PI_BIN_DIR/pi" dir link target
  [ -x "$launcher" ] || return 0
  for dir in "$HOME/.local/bin" "$HOME/bin"; do
    case ":$PATH:" in *":$dir:"*) ;; *) continue ;; esac
    [ -d "$dir" ] && [ -w "$dir" ] || continue
    link="$dir/pi"
    if [ -L "$link" ]; then
      target="$(readlink "$link" 2>/dev/null || true)"
      if [ "$target" = "$launcher" ]; then printf '%s' "$link"; return 0; fi
      note "в $dir своя команда pi — симлинк не трогаю" >&2
      continue
    fi
    if [ -e "$link" ]; then
      note "в $dir своя команда pi — симлинк не трогаю" >&2
      continue
    fi
    if ln -s "$launcher" "$link" 2>/dev/null; then printf '%s' "$link"; return 0; fi
  done
  return 0
}

# PATH для будущих терминалов. Официальный установщик pi обычно делает это сам,
# но полагаться на это нельзя: если строки нет — добавляем свою, ровно один раз.
ensure_profile_path() {
  [ -d "$PI_BIN_DIR" ] || return 0
  local f
  for f in "$HOME/.profile" "$HOME/.bashrc" "$HOME/.zshrc"; do
    [ -f "$f" ] || continue
    if grep -qF '.pi/agent/bin' "$f" 2>/dev/null; then
      note "PATH уже прописан в $f"
      return 0
    fi
    printf '\n# >>> pi (Pi Pharnes DaVinci) >>>\nexport PATH="$HOME/.pi/agent/bin:$PATH"\n# <<< pi (Pi Pharnes DaVinci) <<<\n' >> "$f"
    note "PATH для новых терминалов добавлен в $f"
    return 0
  done
  printf '\n# >>> pi (Pi Pharnes DaVinci) >>>\nexport PATH="$HOME/.pi/agent/bin:$PATH"\n# <<< pi (Pi Pharnes DaVinci) <<<\n' >> "$HOME/.profile"
  note "создан $HOME/.profile со строкой PATH для pi"
}

if [ "$DRYRUN" -eq 0 ] && [ -d "$PI_BIN_DIR" ]; then
  ensure_profile_path
  PI_SHIM="$(ensure_pi_symlink)"
  if [ -n "$PI_SHIM" ]; then
    ok "команда pi доступна в этом окне: $PI_SHIM"
  fi
fi
# <<< pi-path-functions <<<

# Лишняя npm-копия рядом с управляемой установкой — источник путаницы:
# запускается не она, а перевод раньше уходил именно в неё.
if [ -n "$(managed_pi_version)" ] && [ -n "$(npm_pi_version)" ]; then
  note "убираю лишнюю npm-копию pi (она затенена управляемой установкой)"
  npm uninstall -g @earendil-works/pi-coding-agent >/dev/null 2>&1 || true
  if [ -z "$(npm_pi_version)" ]; then
    ok "npm-копия удалена"
  else
    warn "npm-копия осталась: удалите вручную (npm uninstall -g @earendil-works/pi-coding-agent)"
  fi
fi

# Два Node на машине — ловушка. Лаунчер ~/.pi/agent/bin/pi всегда предпочитает
# отдельный Node, который официальный установщик когда-то положил в
# ~/.local/share/pi-node/current. Если там остался Node 20, pi 1.9 падает на
# импорте node:module («does not provide an export named enableCompileCache»),
# хотя в PATH уже Node 22. Откладываем старый каталог, чтобы работал Node из PATH.
standalone_node_root() {
  printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}/pi-node"
}

node_version_ok() {
  local v="$1" major minor
  major="${v%%.*}"
  minor="${v#*.}"; minor="${minor%%.*}"
  [ -n "$major" ] || return 1
  [ "$major" -gt 22 ] && return 0
  [ "$major" -eq 22 ] && [ "$minor" -ge 19 ] && return 0
  return 1
}

repair_stale_standalone_node() {
  local root current exe v pathv
  root="$(standalone_node_root)"
  current="$root/current"
  exe="$current/bin/node"
  [ -x "$exe" ] || return 0
  v="$("$exe" -v 2>/dev/null | tr -d 'v')" || return 0
  [ -n "$v" ] || return 0
  if node_version_ok "$v"; then
    return 0
  fi
  warn "найден отдельный Node $v от прежней установки pi: $current"
  note "лаунчер pi всегда предпочитает его, поэтому pi 1.9 на нём не запускается."
  pathv="$(node -v 2>/dev/null | tr -d 'v')"
  if [ -n "$pathv" ] && node_version_ok "$pathv"; then
    if mv "$current" "$root/old-$v" 2>/dev/null; then
      ok "старый Node $v отложен в $root/old-$v — pi возьмёт Node $pathv из PATH"
    else
      warn "не удалось отложить $current — уберите его вручную"
    fi
  else
    warn "в PATH нет Node 22.19+ — обновите Node или замените $current"
  fi
}

if [ "$DRYRUN" -eq 1 ]; then
  STALE_NODE="$(standalone_node_root)/current/bin/node"
  if [ -x "$STALE_NODE" ]; then
    dry "старый отдельный Node $("$STALE_NODE" -v 2>/dev/null) отложить, чтобы pi взял Node из PATH"
  fi
else
  repair_stale_standalone_node
fi

# --- 3. Исходники ---------------------------------------------------------
step 3 "Исходники"
SRC=""
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" && pwd)"
if [ -d "$HERE/payload" ]; then
  SRC="$HERE"
  ok "локальные файлы: $SRC"
elif [ "$DRYRUN" -eq 1 ]; then
  dry "скачать https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz"
else
  TMPDIR_SRC="$(mktemp -d)"
  note "скачиваю архив с GitHub..."
  # tar.gz, а не zip: tar есть везде, unzip — нет.
  if ! curl -fsSL "https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz" -o "$TMPDIR_SRC/src.tar.gz"; then
    warn "не удалось скачать архив"; exit 1
  fi
  tar -xzf "$TMPDIR_SRC/src.tar.gz" -C "$TMPDIR_SRC"
  SRC="$(find "$TMPDIR_SRC" -maxdepth 1 -type d -name 'Pi_Pharnes_DaVinci-*' | head -n1)"
  ok "архив распакован"
fi

if [ "$DRYRUN" -eq 1 ]; then
  step 4 "Расширение веб-поиска"
  if [ -n "$SRC" ]; then dry "скопировать $SRC/payload/extensions/websearch.ts -> $EXT_DIR/websearch.ts"; else dry "скопировать payload/extensions/websearch.ts в $EXT_DIR"; fi
  if [ -n "$SRC" ]; then dry "скопировать $SRC/payload/extensions/browser-cdp.ts -> $EXT_DIR/browser-cdp.ts"; else dry "скопировать payload/extensions/browser-cdp.ts в $EXT_DIR"; fi
  if [ -n "$SRC" ]; then dry "скопировать каталог $SRC/payload/extensions/ui-pro -> $EXT_DIR/ui-pro"; else dry "скопировать каталог payload/extensions/ui-pro в $EXT_DIR"; fi
  step 5 "Инструменты сборки";     dry "скопировать pi-layout.mjs, pi-ru-commands.mjs, pi-ru-ui.mjs, ru-ui.json, pi-overlay-sync.mjs, pi-self-update.sh, check-integrity.mjs и skills-lazy.mjs в $SCRIPTS_DIR (со старых tools/ — перенести)"
  step 6 "Конфигурация";           dry "node payload/scripts/pi-configure.mjs --templates payload/config (из скачанного архива)"
  step 7 "Русский интерфейс и надстройка"; dry "node $SCRIPTS_DIR/pi-overlay-sync.mjs --force (меню и интерфейс поверх активного pi)"
  dry "положить симлинк pi в каталог из PATH (команда заработает сразу, без нового терминала)"
  dry "дописать PATH для новых терминалов в ~/.profile, ~/.bashrc или ~/.zshrc"
  echo ""; echo "  Режим --dry-run: ничего не изменено."
  exit 0
fi

mkdir -p "$EXT_DIR" "$SCRIPTS_DIR"

# pi 1.8+ объединил hooks и tools в extensions и предупреждает о посторонних файлах в tools/.
# Старая раскладка: переносим наши скрипты в scripts/ и убираем пустой каталог.
LEGACY_TOOLS_DIR="$AGENT_DIR/tools"
if [ -d "$LEGACY_TOOLS_DIR" ]; then
  for f in "$LEGACY_TOOLS_DIR"/pi-*; do
    [ -e "$f" ] || continue
    mv -f "$f" "$SCRIPTS_DIR/$(basename "$f")"
    ok "перенесено из старого tools/: $(basename "$f")"
  done
  rmdir "$LEGACY_TOOLS_DIR" 2>/dev/null || true
fi

# --- 4. Расширение веб-поиска ----------------------------------------------
step 4 "Расширение веб-поиска"
SRC_EXT="$SRC/payload/extensions/websearch.ts"
DST_EXT="$EXT_DIR/websearch.ts"
if [ ! -f "$SRC_EXT" ]; then warn "не найден $SRC_EXT"; exit 1; fi
if [ -f "$DST_EXT" ] && cmp -s "$DST_EXT" "$SRC_EXT" && [ "$FORCE" -eq 0 ]; then
  ok "websearch.ts уже установлен (без изменений)"
else
  if [ -f "$DST_EXT" ]; then
    STAMP="$(date +%Y%m%d-%H%M%S)"
    cp "$DST_EXT" "$DST_EXT.bak-$STAMP"
    note "старый файл: websearch.ts.bak-$STAMP"
  fi
  cp "$SRC_EXT" "$DST_EXT"
  ok "websearch.ts установлен"
fi

# --- 4b. Расширение браузера (CDP) -----------------------------------------
SRC_CDP="$SRC/payload/extensions/browser-cdp.ts"
DST_CDP="$EXT_DIR/browser-cdp.ts"
if [ ! -f "$SRC_CDP" ]; then
  warn "не найден $SRC_CDP"
else
  if [ -f "$DST_CDP" ] && cmp -s "$DST_CDP" "$SRC_CDP" && [ "$FORCE" -eq 0 ]; then
    ok "browser-cdp.ts уже установлен (без изменений)"
  else
    if [ -f "$DST_CDP" ]; then
      STAMP="$(date +%Y%m%d-%H%M%S)"
      cp "$DST_CDP" "$DST_CDP.bak-$STAMP"
      note "старый файл: browser-cdp.ts.bak-$STAMP"
    fi
    cp "$SRC_CDP" "$DST_CDP"
    ok "browser-cdp.ts установлен (браузер через CDP)"
  fi
fi

# --- 4c. Оформление интерфейса (ui-pro) --------------------------------------
# Каталог из трёх файлов: markdown-блоки кода, полоса контекста, анимация имени.
SRC_UI="$SRC/payload/extensions/ui-pro"
DST_UI="$EXT_DIR/ui-pro"
if [ ! -d "$SRC_UI" ]; then
  warn "не найден $SRC_UI — оформление интерфейса пропущено"
else
  UI_SAME=1
  for name in index.ts lib.mjs package.json activity.mjs panel.ts; do
    if [ ! -f "$SRC_UI/$name" ]; then UI_SAME=0; continue; fi
    if [ ! -f "$DST_UI/$name" ] || ! cmp -s "$DST_UI/$name" "$SRC_UI/$name"; then UI_SAME=0; fi
  done
  if [ "$UI_SAME" -eq 1 ] && [ "$FORCE" -eq 0 ]; then
    ok "ui-pro уже установлен (без изменений)"
  else
    if [ -d "$DST_UI" ]; then
      # Бэкап — ВНЕ extensions/: pi грузит каждый подкаталог extensions как
      # расширение, и ui-pro.bak-... ломал запуск.
      BACKUP_ROOT="$AGENT_DIR/backups"
      mkdir -p "$BACKUP_ROOT"
      for legacy in "$DST_UI".bak-*; do
        [ -d "$legacy" ] || continue
        mv "$legacy" "$BACKUP_ROOT/$(basename "$legacy")"
        note "убрано из extensions: $(basename "$legacy")"
      done
      STAMP="$(date +%Y%m%d-%H%M%S)"
      mv "$DST_UI" "$BACKUP_ROOT/ui-pro.bak-$STAMP"
      note "старый каталог убран в backups/ui-pro.bak-$STAMP"
    fi
    mkdir -p "$DST_UI"
    for name in index.ts lib.mjs package.json activity.mjs panel.ts; do
      cp "$SRC_UI/$name" "$DST_UI/$name"
    done
    ok "ui-pro установлен (markdown в сообщениях, полоса контекста, анимация имени)"
  fi
fi

# Версия сборки: команда /build показывает её и проверяет обновления.
if [ -f "$SRC/payload/extensions/build-info.ts" ]; then
  if [ -f "$EXT_DIR/build-info.ts" ] && cmp -s "$EXT_DIR/build-info.ts" "$SRC/payload/extensions/build-info.ts"; then
    ok "build-info.ts уже установлен"
  else
    cp "$SRC/payload/extensions/build-info.ts" "$EXT_DIR/build-info.ts"
    ok "build-info.ts установлен (/build)"
  fi
fi

if [ -f "$SRC/VERSION" ]; then
  BUILD_VERSION="$(tr -d '[:space:]' < "$SRC/VERSION")"
  if [ -n "$BUILD_VERSION" ]; then
    printf '{\n  "version": "%s",\n  "installedAt": "%s",\n  "channel": "main",\n  "repository": "Ydjin1984/Pi_Pharnes_DaVinci"\n}\n' \
      "$BUILD_VERSION" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$AGENT_DIR/build-version.json"
    ok "версия сборки: $BUILD_VERSION"
  fi
fi

# Управление компьютером опирается на UI Automation и работает только в Windows.
note "computer-use (управление окнами и программами) — только Windows, пропущено"

# --- 5. Инструменты сборки -------------------------------------------------
step 5 "Инструменты сборки"
for name in pi-layout.mjs pi-ru-commands.mjs pi-ru-ui.mjs ru-ui.json pi-overlay-sync.mjs pi-self-update.sh check-integrity.mjs skills-lazy.mjs; do
  if [ ! -f "$SRC/payload/scripts/$name" ]; then warn "не найден $name — пропущено"; continue; fi
  if [ -f "$SCRIPTS_DIR/$name" ] && cmp -s "$SCRIPTS_DIR/$name" "$SRC/payload/scripts/$name"; then
    ok "$name уже установлен"
  else
    cp "$SRC/payload/scripts/$name" "$SCRIPTS_DIR/$name"
    chmod +x "$SCRIPTS_DIR/$name" 2>/dev/null || true
    ok "$name установлен"
  fi
done

# --- 6. Конфигурация -------------------------------------------------------
step 6 "Конфигурация"
CONF_ARGS=("$SRC/payload/scripts/pi-configure.mjs" --templates "$SRC/payload/config")
if [ "$NO_CONFIG" -eq 1 ]; then CONF_ARGS+=(--no-mcp --no-context); fi
if [ "$NO_HOOK" -eq 1 ]; then CONF_ARGS+=(--no-hook); fi
if ! node "${CONF_ARGS[@]}"; then warn "настройка конфигурации завершилась с ошибкой"; fi

# --- 7. Слой 1: надстройка поверх официального pi --------------------------
step 7 "Русский интерфейс и надстройка"
if [ -f "$SCRIPTS_DIR/pi-overlay-sync.mjs" ] && node "$SCRIPTS_DIR/pi-overlay-sync.mjs" --force; then
  ok "надстройка накатана поверх pi (меню и интерфейс)"
elif [ -f "$SCRIPTS_DIR/pi-ru-commands.mjs" ] && node "$SCRIPTS_DIR/pi-ru-commands.mjs"; then
  ok "меню по / переведено"
  if [ -f "$SCRIPTS_DIR/pi-ru-ui.mjs" ]; then
    node "$SCRIPTS_DIR/pi-ru-ui.mjs" || warn "русификация интерфейса не применилась"
  fi
else
  warn "надстройка не накаталась — запустите вручную: node $SCRIPTS_DIR/pi-overlay-sync.mjs --force"
fi

# целостность активного экземпляра pi
if [ -f "$SCRIPTS_DIR/check-integrity.mjs" ]; then
  node "$SCRIPTS_DIR/check-integrity.mjs" || warn "пакет pi неполный: переустановите его официальным установщиком (https://pi.dev)"
fi

# --- 8. Модель -------------------------------------------------------------
step 8 "Модель"
if [ -f "$AGENT_DIR/models.json" ]; then
  if grep -q "Апикей" "$AGENT_DIR/models.json" 2>/dev/null; then
    warn "впишите свои API-ключи вместо «Апикей»"
    note "файл: $AGENT_DIR/models.json"
    note "после правки проверьте: pi --list-models"
  else
    ok "models.json уже есть — не трогаю"
  fi
else
  warn "models.json не создан — проверьте payload/config/models.template.json"
fi

# --- 9. Проверка -----------------------------------------------------------
step 9 "Проверка"
MANAGED_VERSION="$(managed_pi_version)"
NPM_VERSION="$(npm_pi_version)"
if [ -n "$MANAGED_VERSION" ]; then
  ok "официальный pi $MANAGED_VERSION — управляемая установка"
elif [ -n "$NPM_VERSION" ]; then
  ok "официальный pi $NPM_VERSION — глобальный npm-пакет"
  if [ ! -d "$(npm_pi_dir)/dist/bundle/chunks" ]; then
    warn "у этого pi другая раскладка — надстройка (перевод) к нему не применится."
    note "Нужен pi 1.9+ на Node 22.19+. Обновите Node и запустите установщик снова."
  fi
elif command -v pi >/dev/null 2>&1; then
  ok "pi найден в PATH — версия не определена"
else
  warn "pi не найден в PATH — повторите установку"
fi
# Команда должна работать в ЭТОМ окне, а не «в следующем». Симлинк кладётся в
# каталог, который уже есть в PATH, поэтому проверяем именно его: установщик
# добавил ~/.pi/agent/bin в своё окружение в любом случае, и такая проверка
# ничего бы не сказала о реальном окне пользователя.
if [ -n "${PI_SHIM:-}" ] && [ -x "$PI_SHIM" ]; then
  ok "команда pi видна в текущем окне: $PI_SHIM"
elif [ -x "$AGENT_DIR/bin/pi" ]; then
  note "в этом окне команда pi ещё не видна — выполните одну строку:"
  note '  export PATH="$HOME/.pi/agent/bin:$PATH"'
  note "в новых терминалах pi будет доступен сам (PATH прописан в профиле)"
fi

# Смоук-тест: команда есть — значит должен и запускаться. Частая причина отказа
# при этом — второй, старый Node (см. repair_stale_standalone_node выше).
if command -v pi >/dev/null 2>&1; then
  if PI_RUN="$(pi --version 2>&1)"; then
    ok "pi запускается: $PI_RUN"
  else
    warn "pi установлен, но не запускается."
    note "частая причина — старый отдельный Node в $(standalone_node_root)/current"
    note "проверьте: $(standalone_node_root)/current/bin/node -v (нужен 22.19+)"
    note "лечение: mv \"$(standalone_node_root)/current\" \"$(standalone_node_root)/old-node\""
  fi
fi

echo ""
echo "  Готово!"
if [ -n "${PI_SHIM:-}" ] && [ -x "$PI_SHIM" ]; then
  echo "  Запустите: pi"
else
  echo "  Запустите pi — для ЭТОГО окна сначала одна строка:"
  echo "    export PATH=\"\$HOME/.pi/agent/bin:\$PATH\""
fi
echo "  В pi нажмите \"/\" — меню на русском."
echo "  Обновление pi: pi update — официальный pi обновляется сам,"
echo "  наша надстройка накатывается поверх автоматически."
echo "  Обновление сборки: /build update внутри pi."
echo ""
