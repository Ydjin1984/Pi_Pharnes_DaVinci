#!/usr/bin/env bash
# tests/install/node-linux.sh — живая проверка автоустановки Node.
#
# Установщик должен доводить чистую машину до рабочего pi: если Node нет или он
# старее 22.19, Node 22 LTS скачивается с nodejs.org в ~/.local/node (без root).
# Тест качает ~30 МБ, поэтому в CI запускается только с PI_TEST_NODE_INSTALL=1.
#
# Запуск: bash tests/install/node-linux.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

if [ "${PI_TEST_NODE_INSTALL:-0}" != "1" ]; then
  echo "  SKIP живая установка Node (нужен PI_TEST_NODE_INSTALL=1 — качает ~30 МБ)"
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

export HOME="$WORK/home"
mkdir -p "$HOME"
# Минимальный PATH без Node: так проверяется именно автоустановка.
export PATH="/usr/local/bin:/usr/bin:/bin"

fail() { echo "  FAIL $1"; exit 1; }
pass() { echo "  OK   $1"; }
note() { echo "       $1" >&2; }
warn() { echo "   !   $1" >&2; }
ok()   { echo "   OK  $1"; }
dry()  { echo "   [dry-run] $1"; }
DRYRUN=0

if command -v node >/dev/null 2>&1; then
  note "в PATH уже есть node ($(node -v)) — проверяем именно скачивание в ~/.local/node"
fi

awk '/^# >>> pi-node-functions >>>/{f=1;next} /^# <<< pi-node-functions <<</{f=0} f' \
  "$ROOT/install.sh" > "$WORK/block.sh"
grep -q 'install_node_lts()' "$WORK/block.sh" \
  || fail "блок pi-node-functions не найден по маркерам в install.sh"

cat > "$WORK/run.sh" <<PRELUDE2
set -euo pipefail
note() { echo "       \$1" >&2; }
warn() { echo "   !   \$1" >&2; }
ok()   { echo "   OK  \$1"; }
dry()  { echo "   [dry-run] \$1"; }
DRYRUN=0
PRELUDE2
cat "$WORK/block.sh" >> "$WORK/run.sh"
cat >> "$WORK/run.sh" <<'CALL'
install_node_lts
echo "NODE_BIN=$(command -v node)"
node -v
CALL

bash "$WORK/run.sh" > "$WORK/out.txt" 2>&1 || { cat "$WORK/out.txt"; fail "install_node_lts завершился ошибкой"; }
pass "Node скачан и распакован"

[ -x "$HOME/.local/node/bin/node" ] || fail "нет $HOME/.local/node/bin/node"
pass "Node лежит в ~/.local/node"

V="$("$HOME/.local/node/bin/node" -v | tr -d 'v')"
MAJOR="${V%%.*}"
MINOR="${V#*.}"; MINOR="${MINOR%%.*}"
{ [ "$MAJOR" -gt 22 ] || { [ "$MAJOR" -eq 22 ] && [ "$MINOR" -ge 19 ]; }; } \
  || fail "установлен Node $V, а нужен 22.19+"
pass "версия Node: $V"

echo ""
echo "  Все проверки пройдены"
