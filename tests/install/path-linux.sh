#!/usr/bin/env bash
# tests/install/path-linux.sh — живая проверка POSIX-части установщика:
# команда pi должна становиться доступной СРАЗУ, без нового терминала.
#
# Почему живая: «curl … | bash» выполняется отдельным процессом, и его
# export PATH на открытый терминал не влияет (см. CHANGELOG 2.8.2). Поэтому
# установщик кладёт симлинк в каталог, который уже есть в PATH.
#
# Запуск: bash tests/install/path-linux.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

HOME_TEST="$WORK/home"
mkdir -p "$HOME_TEST/.local/bin" "$HOME_TEST/.pi/agent/bin"
export HOME="$HOME_TEST"
printf '#!/bin/sh\necho 1.9.0\n' > "$HOME/.pi/agent/bin/pi"
chmod +x "$HOME/.pi/agent/bin/pi"
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
unset PI_AGENT_DIR 2>/dev/null || true
unset PI_MANAGED_INSTALL_ROOT 2>/dev/null || true

fail() { echo "  FAIL $1"; exit 1; }
pass() { echo "  OK   $1"; }

bash -n "$ROOT/install.sh" || fail "синтаксис install.sh"
pass "синтаксис install.sh"

# Блок функций вырезаем по маркерам: тест обязан проверять НАСТОЯЩИЙ код,
# а не его копию в тесте.
awk '/^# >>> pi-path-functions >>>/{f=1;next} /^# <<< pi-path-functions <<</{f=0} f' \
  "$ROOT/install.sh" > "$WORK/block.sh"
grep -q 'ensure_pi_symlink()' "$WORK/block.sh" \
  || fail "блок pi-path-functions не найден по маркерам в install.sh"

cat > "$WORK/run.sh" <<'PRELUDE'
set -euo pipefail
note() { echo "       $1" >&2; }
ok()   { echo "   OK  $1"; }
DRYRUN=0
AGENT_DIR="$HOME/.pi/agent"
PI_BIN_DIR="$AGENT_DIR/bin"
PRELUDE
cat "$WORK/block.sh" >> "$WORK/run.sh"

bash "$WORK/run.sh" >/dev/null || fail "блок функций завершился ошибкой"
pass "функции отработали"

[ -L "$HOME/.local/bin/pi" ] || fail "симлинк ~/.local/bin/pi не создан"
pass "симлинк создан: $(readlink "$HOME/.local/bin/pi")"

[ -x "$HOME/.local/bin/pi" ] || fail "симлинк не исполняемый"
VERSION="$("$HOME/.local/bin/pi")"
[ "$VERSION" = "1.9.0" ] || fail "через симлинк вернулось '$VERSION' вместо 1.9.0"
pass "через симлинк запускается pi ($VERSION)"

grep -q '.pi/agent/bin' "$HOME/.profile" 2>/dev/null \
  || fail "PATH не прописан в ~/.profile"
pass "PATH для новых терминалов прописан в ~/.profile"

bash "$WORK/run.sh" >/dev/null 2>&1
COUNT="$(grep -c '.pi/agent/bin' "$HOME/.profile")"
[ "$COUNT" -eq 1 ] || fail "строка PATH добавлена $COUNT раз вместо 1"
pass "повторный запуск идемпотентен"

echo ""
echo "  Все проверки пройдены"
