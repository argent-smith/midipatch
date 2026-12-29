#!/usr/bin/env bash
set -euo pipefail
cd "$1"
test -z "$(find . -name routes.json -print)"
grep -q 'reference/index.html' midipatch.html
grep -q 'midipatch/architecture.html' reference/index.html
test -s reference/midipatch/architecture.html
cd midipatch-macos-arm64
test -s docs/routing.md
test "$(find docs -type f | wc -l)" -eq 2
cmp routes.example.json config/routes.example.json
config="$HOME/.config/midipatch/routes.json"
mkdir -p "$(dirname "$config")"
awk '/^```json/{copy=1;next} /^```/{copy=0} copy' docs/quick-start.md > "$config"
echo '{"devices":{},"routes":[]}' > "$HOME/bad.json"
check_locale() {
  export MIDIPATCH_LANG="$1"
  ./midipatch --help=plain > "$HOME/help"
  grep -q midipatch "$HOME/help"
  test "$(./midipatch check)" = "$2 1"
  test "$(./midipatch check -c routes.example.json)" = "$2 6"
  local rc=0
  ./midipatch check -c "$HOME/bad.json" > "$HOME/error" 2>&1 || rc=$?
  test "$rc" = 123
  grep -F "$3" "$HOME/error"
}
check_locale en 'Routes:' 'No routes'
check_locale ru 'Маршрутов:' 'Нет маршрутов'
