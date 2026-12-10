#!/usr/bin/env bash
# tests/install/path-linux.sh — живая проверка POSIX-части установщика:
# команда pi должна становиться доступной СРАЗУ, без нового терминала, и шим
# должен сам подставлять Node, установленный установщиком в ~/.local/node.
#
# Почему живая: «curl … | bash» выполняется отдельным процессом, и его
# export PATH на открытый терминал не влияет (см. CHANGELOG 2.8.2/2.8.3).
#
# Запуск: bash tests/install/path-linux.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

HOME_TEST="$WORK/home"
# ~/.local/bin намеренно НЕ создаём: установщик обязан создать его сам.
mkdir -p "$HOME_TEST/.pi/agent/bin" "$HOME_TEST/.local/node/bin"
export HOME="$HOME_TEST"
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
unset PI_AGENT_DIR 2>/dev/null || true
unset PI_MANAGED_INSTALL_ROOT 2>/dev/null || true

# Фальшивый pi: сообщает, видит ли он Node из ~/.local/node, и свою версию.
cat > "$HOME/.pi/agent/bin/pi" <<'FAKE'
#!/bin/sh
case ":$PATH:" in
  *":$HOME/.local/node/bin:"*) echo "node-path-ok" ;;
  *) echo "node-path-missing" ;;
esac
echo "1.9.0"
FAKE
chmod +x "$HOME/.pi/agent/bin/pi"

fail() { echo "  FAIL $1"; exit 1; }
pass() { echo "  OK   $1"; }

bash -n "$ROOT/install.sh" || fail "синтаксис install.sh"
pass "синтаксис install.sh"

# Блок функций вырезаем по маркерам: тест обязан проверять НАСТОЯЩИЙ код.
awk '/^# >>> pi-path-functions >>>/{f=1;next} /^# <<< pi-path-functions <<</{f=0} f' \
  "$ROOT/install.sh" > "$WORK/block.sh"
grep -q 'ensure_pi_shim()' "$WORK/block.sh" \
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

[ -d "$HOME/.local/bin" ] || fail "установщик не создал ~/.local/bin"
pass "каталог ~/.local/bin создан"

[ -f "$HOME/.local/bin/pi" ] || fail "шим ~/.local/bin/pi не создан"
pass "шим создан: ~/.local/bin/pi"

[ -x "$HOME/.local/bin/pi" ] || fail "шим не исполняемый"
OUT="$("$HOME/.local/bin/pi")"
echo "$OUT" | grep -q "node-path-ok" \
  || fail "шим не подставил ~/.local/node/bin в PATH: $OUT"
pass "шим сам подставляет Node из ~/.local/node"

echo "$OUT" | grep -q "1.9.0" || fail "через шим не запускается pi: $OUT"
pass "через шим запускается pi (1.9.0)"

grep -qF 'Pi Pharnes DaVinci shim' "$HOME/.local/bin/pi" \
  || fail "у шима нет маркера (не отличить от чужой команды)"
pass "шим помечен своим маркером"

grep -q '.pi/agent/bin' "$HOME/.profile" 2>/dev/null \
  || fail "PATH для pi не прописан в ~/.profile"
pass "PATH для новых терминалов прописан в ~/.profile"

bash "$WORK/run.sh" >/dev/null 2>&1
COUNT="$(grep -c '.pi/agent/bin' "$HOME/.profile")"
[ "$COUNT" -eq 1 ] || fail "строка PATH добавлена $COUNT раз вместо 1"
pass "повторный запуск идемпотентен"

echo ""
echo "  Все проверки пройдены"
