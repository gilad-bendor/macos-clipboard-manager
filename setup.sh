#!/bin/bash
# Sets up the clipboard manager; safe to run again at any time. In this order:
#   1. Hammerspoon is installed, and allowed under Accessibility (it guides you, and waits until you allow it);
#   2. Hammerspoon's init.lua has one line, require("clipboard-manager"), which loads the module from this folder
#      (through a symlink beside init.lua);
#   3. Hammerspoon runs it;
#   4. Hammerspoon starts at login, if you say yes.
# Undo: ./uninstall.sh
set -euo pipefail

repo="$(cd "$(dirname "$0")" && pwd -P)"
module="clipboard-manager"
line="require(\"$module\")"
wait_seconds="${SETUP_WAIT_SECONDS:-15}"

say() { printf '%s\n' "$@"; }
fail() { printf '%s\n' "$@" >&2; exit 1; }

# 1. Hammerspoon ----------------------------------------------------------------------------------------------------

app="${HAMMERSPOON_APP:-}"
if [ -z "$app" ]; then
  for candidate in /Applications/Hammerspoon.app "$HOME/Applications/Hammerspoon.app"; do
    if [ -d "$candidate" ]; then app="$candidate"; break; fi
  done
fi
[ -n "$app" ] || fail "Hammerspoon is not installed. Install it, then run this again:" "  brew install --cask hammerspoon"

scratch="$(mktemp -d)"
ours=""                                                  # while Hammerspoon runs on our scratch configuration: its pid, or "starting"
pid() { pgrep -U "$(id -u)" -x Hammerspoon | head -1; }
finish() {
  if [ "$ours" = starting ] || { [ -n "$ours" ] && [ "$ours" = "$(pid)" ]; }; then
    pkill -U "$(id -u)" -x Hammerspoon || true
    echo "Hammerspoon was quit: this script had started it with a temporary configuration. Open it as usual." >&2
  fi
  rm -rf "$scratch"
}
trap finish EXIT
trap 'exit 130' INT TERM HUP

running() { pgrep -U "$(id -u)" -x Hammerspoon > /dev/null; }

# Runs Lua in Hammerspoon and prints its result; nothing when Hammerspoon does not answer. -a: no dialog when it is not
# running. Its reply can get lost, so it is not waited for more than about 6 s.
ask() {
  "$app/Contents/Frameworks/hs/hs" -a -q -t 4 -c "$1" < /dev/null > "$scratch/reply" 2> /dev/null &
  local pid=$! tries=0
  while kill -0 "$pid" 2> /dev/null && [ $tries -lt 60 ]; do sleep 0.1; tries=$((tries + 1)); done
  kill "$pid" 2> /dev/null || true
  wait "$pid" 2> /dev/null || true
  cat "$scratch/reply"
}

# replace <file> <new content's file>: the whole new content or, on any failure (a full disk), the file as it was. A symlink
# stays one.
replace() {
  local real copy
  real="$(readlink -f "$1")" && copy="$(mktemp "$real.XXXXXX")" || return 1
  if cp -p "$real" "$copy" && cat "$2" > "$copy" && cmp -s "$2" "$copy" && mv -f "$copy" "$real"; then return 0; fi
  rm -f "$copy"
  return 1
}

# Our tools cut a line at a NUL byte.
has_nul() { [ "$(LC_ALL=C tr -d '\0' < "$1" | wc -c)" != "$(wc -c < "$1")" ]; }

# until_reply <lua> <wanted>: asks once a second, up to wait_seconds.
until_reply() {
  local tries=0
  while [ "$(ask "$1")" != "$2" ]; do
    tries=$((tries + 1))
    [ $tries -lt "$wait_seconds" ] || return 1
    sleep 1
  done
}

# To be asked anything, Hammerspoon must have loaded hs.ipc. When it is not running, it is started for this script with a
# configuration that does only that; nothing of it stays.
if running && [ "$(ask 'return "yes"')" != "yes" ]; then
  say "Hammerspoon is running, but this script cannot talk to it (its configuration does not load hs.ipc)." \
      "Please quit it: its menu-bar icon > Quit Hammerspoon. This script goes on by itself, and starts it again."
  while running; do sleep 1; done
fi
if ! running; then
  echo 'require("hs.ipc")' > "$scratch/init.lua"
  ours=starting
  open -g -a "$app" --args -MJConfigFile "$scratch/init.lua"
  until_reply 'return "yes"' yes ||
    fail "Hammerspoon did not start. Open it once by hand (macOS may ask you to confirm), quit it, then run this again."
  ours="$(pid)"; ours="${ours:-starting}"
fi

trusted='return tostring(hs.accessibilityState(false))'
if [ "$(ask "$trusted")" != "true" ]; then
  say "" "Hammerspoon needs the Accessibility permission, to see the double taps and to paste." \
      "In the window that opens (System Settings > Privacy & Security > Accessibility), turn on Hammerspoon." \
      "If it is on already, turn it off and on again. If it is not in the list, add $app with +." \
      "" "Waiting for it... (Ctrl-C to stop; nothing has been changed yet)"
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility" || true
  silent=0
  while true; do
    reply="$(ask "$trusted")"
    [ "$reply" != "true" ] || break
    running || fail "Hammerspoon was quit. Run this again."
    if [ -n "$reply" ]; then silent=0; else silent=$((silent + 1)); fi
    [ $silent -lt 10 ] || fail "Hammerspoon stopped answering. Quit it, then run this again."
    sleep 2
  done
fi
say "Accessibility: allowed"

# 2. init.lua -------------------------------------------------------------------------------------------------------

# Hammerspoon can be told to keep its configuration elsewhere.
init="$(defaults read org.hammerspoon.Hammerspoon MJConfigFile 2> /dev/null || true)"
case "$init" in
  "") init="$HOME/.hammerspoon/init.lua" ;;
  "~/"*) init="$HOME/${init#"~/"}" ;;
esac
link="$(dirname "$init")/$module"

mkdir -p "$(dirname "$init")"
if [ -e "$link" ] && [ ! -L "$link" ]; then
  fail "$link exists and is not a symlink: move it away, then run this again."
fi
if [ -e "$link.lua" ]; then
  fail "$link.lua exists and would be loaded instead: move it away, then run this again."
fi

# compiles <file>: by a definite answer only, because lines are kept or removed by it.
compiles() {
  local reply tries=0
  while true; do
    reply="$(ask "return tostring(loadfile('$1') ~= nil)")"
    case "$reply" in true) return 0 ;; false) return 1 ;; esac
    tries=$((tries + 1)); [ $tries -lt 3 ] || fail "Hammerspoon stopped answering, so $init was not changed. Run this again."
  done
}

[ -f "$init" ] || : > "$init"
if has_nul "$init"; then fail "$init is not a plain text file, so nothing was changed."; fi
compiles "$init" || fail "$init has a syntax error, so nothing was changed." \
  "Fix it (Hammerspoon's console shows it), then run this again."

# top_level <line number>: whether a statement of the file itself starts there. Then what is above it is complete; inside a
# comment, a string, a function or a condition it is not.
top_level() {
  awk -v n="$1" 'NR >= n { exit } { print }' "$init" > "$scratch/above.lua"
  compiles "$scratch/above.lua"
}

# The first line that loads the module is kept, however it is written. Later ones that do nothing else are removed; not one
# that puts it into a local variable, which the user's code may use.
sp='[[:space:]]*'
call="require${sp}[(]?${sp}[\"']${module}[\"']${sp}[)]?${sp};?${sp}(--([^[].*)?)?\$"
own="^${sp}local[[:space:]]+[A-Za-z_][A-Za-z0-9_]*${sp}=${sp}${call}"
kept="" drop=""
for n in $(grep -nE "$own|^${sp}${call}" "$init" | cut -d: -f1); do
  if ! top_level "$n"; then continue; fi
  if [ -z "$kept" ]; then kept="$n"
  elif ! awk -v n="$n" 'NR == n' "$init" | grep -qE "$own"; then drop="$drop $n"; fi
done

new="$scratch/new.lua"
appended() { awk '{ print }' "$init"; echo "$line"; }     # awk: a last line without a newline gets one
prepended() { echo "$line"; cat "$init"; }
without_drop() { awk -v drop="$drop " 'index(drop, " " NR " ") { next } { print }' "$init"; }
# build <command>: its output as the new content, checked: a full disk can cut it short.
build() {
  "$@" > "$new" && "$@" | cmp -s - "$new" || fail "A temporary file could not be written (is the disk full?): $init is as it was."
}
if [ -z "$kept" ]; then
  build appended
  compiles "$new" || build prepended                     # Lua allows nothing after a final return: the line then goes first
elif [ -n "$drop" ]; then
  build without_drop
else
  build cat "$init"
fi
compiles "$new" || fail "$init could not be changed safely, so nothing was changed. Add this line to it yourself: $line"

ln -sfn "$repo/$module" "$link"
if cmp -s "$init" "$new"; then
  say "$init: loads it already"
else
  replace "$init" "$new" || fail "$init could not be written (a full disk, or a read-only file?): it is as it was."
  say "$init: now loads it, with one line: $line"
fi

# 3. Load it --------------------------------------------------------------------------------------------------------

if [ -n "$ours" ]; then
  pkill -U "$(id -u)" -x Hammerspoon || true
  tries=0
  while running; do
    tries=$((tries + 1)); [ $tries -lt 50 ] || fail "Hammerspoon does not quit. Quit it by hand, then run this again."
    sleep 0.2
  done
  ours=""
  open -g -a "$app"
else
  # The global is gone once the reload has happened.
  until_reply 'clipboard_manager_setup = hs.timer.doAfter(0.3, hs.reload) return "ok"' ok ||
    fail "Hammerspoon did not take the request to reload. Pick Reload Config in its menu-bar icon's menu."
fi
state="if clipboard_manager_setup then return 'not reloaded' end local m = package.loaded[\"$module\"]; return m and m.statusTable and tostring(m.statusTable().started) or 'not loaded'"
if ! until_reply "$state" true; then
  fail "The clipboard manager is not running yet. Try Hammerspoon's menu-bar icon > Reload Config. Its console says why: its menu-bar icon > Console..."
fi
say "" "The clipboard manager is running: look for the clipboard icon in the menu bar." \
    "Copy something, then tap the left Option key twice."

# 4. Start at login: a setting of the whole Hammerspoon, so only if the user says so ----------------------------------

if [ "$(ask 'return tostring(hs.autoLaunch())')" = "false" ]; then
  by_hand="turn on Launch Hammerspoon at login: its menu-bar icon > Preferences..."
  answer=no
  if [ -t 0 ] || [ -n "${SETUP_ASK:-}" ]; then
    say "" "Hammerspoon does not start at login, so after a restart the clipboard manager would not run."
    read -r -p "Start Hammerspoon at login? [Y/n] " answer || answer=no       # no answer at all (Ctrl-D) is a no
  fi
  case "$answer" in
    "" | [Yy] | [Yy][Ee][Ss])
      ask 'hs.autoLaunch(true) return "ok"' > /dev/null
      if [ "$(ask 'return tostring(hs.autoLaunch())')" = "true" ]; then
        say "Hammerspoon now starts at login."
      else
        say "That did not work. To do it yourself, $by_hand"
      fi ;;
    *) say "To have it after a restart, $by_hand" ;;
  esac
fi
