#!/bin/bash
# Runs every unit suite with a standalone Lua (5.4 or 5.5: brew install lua). Hammerspoon is not needed.
cd "$(dirname "$0")/.." || exit 1
lua="${LUA:-$(command -v lua5.4 || command -v lua)}"
[ -n "$lua" ] || { echo "no Lua found: brew install lua" >&2; exit 1; }
failed=0
for suite in tests/*.test.lua; do
  output="$("$lua" "$suite" 2>&1)" || { failed=1; printf '%s\n' "$output" | grep -v '^ok - '; }
  echo "$(basename "$suite"): $(printf '%s\n' "$output" | tail -1)"
done
LUA="$lua" tests/setup.test.sh || failed=1
exit $failed
