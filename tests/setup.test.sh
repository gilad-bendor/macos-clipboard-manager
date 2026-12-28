#!/bin/bash
# setup.sh and uninstall.sh against scratch homes and a stand-in Hammerspoon: the real ones are never touched.
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
scratch="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$scratch"' EXIT
line='require("clipboard-manager")'
lua="${LUA:-$(command -v lua5.4 || command -v lua)}"
tests=0 failed=0

# The stand-in: state files in $FAKE (running, noipc, ax, mjconfig), and the commands setup.sh runs, first on PATH.
bin="$scratch/bin"; app="$scratch/Hammerspoon.app"; mkdir -p "$bin" "$app/Contents/Frameworks/hs"
fake() { printf '#!/bin/bash\n%s\n' "$2" > "$1"; chmod +x "$1"; }
fake "$bin/pgrep" '[ -e "$FAKE/running" ] && cat "$FAKE/running"'
fake "$bin/pkill" 'rm -f "$FAKE/running"'
# While Hammerspoon does not answer (noipc), the user quits it at the third long wait.
fake "$bin/sleep" 'if [ -e "$FAKE/noipc" ] && [ "$1" = 1 ]; then
  echo x >> "$FAKE/waits"; [ "$(wc -l < "$FAKE/waits")" -lt 3 ] || rm -f "$FAKE/running" "$FAKE/noipc"
fi
exec /bin/sleep 0.01'
fake "$bin/defaults" '[ -e "$FAKE/mjconfig" ] && cat "$FAKE/mjconfig"'
# full: a copy is cut short, as on a full disk.
fake "$bin/cp" 'if [ -e "$FAKE/full" ]; then for to; do :; done; head -c 5 "$2" > "$to"; exit 1; fi; exec /bin/cp "$@"'
fake "$bin/open" 'echo "$*" >> "$FAKE/opened"
case "$*" in
  *Privacy_Accessibility*) if [ -e "$FAKE/mute" ]; then
    touch "$FAKE/noipc"; if [ -e "$FAKE/restart" ]; then echo 22 > "$FAKE/running"; fi; else echo true > "$FAKE/ax"; fi ;;
  *) [ -e "$FAKE/broken" ] || echo 11 > "$FAKE/running" ;;
esac'
fake "$app/Contents/Frameworks/hs/hs" '[ -e "$FAKE/running" ] || exit 75
[ ! -e "$FAKE/noipc" ] || exit 69
while [ "$1" != -c ]; do shift; done
case "$2" in
  *accessibilityState*) cat "$FAKE/ax" ;;
  *"hs.autoLaunch(true)"*) echo ok; echo set >> "$FAKE/loginset"; [ -e "$FAKE/nologin" ] || echo true > "$FAKE/login" ;;
  *hs.autoLaunch*) cat "$FAKE/login" 2> /dev/null || echo true ;;
  *hs.reload*) [ -e "$FAKE/deaf" ] || { echo ok; touch "$FAKE/reloaded"; } ;;
  *package.loaded*) echo true ;;
  *loadfile*) # lossy: every second reply gets lost; silent: all of them
    if [ -e "$FAKE/silent" ]; then exit 0; fi
    if [ -e "$FAKE/lossy" ]; then
      if [ -e "$FAKE/next" ]; then rm "$FAKE/next"; else touch "$FAKE/next"; exit 0; fi
    fi
    '"'$lua'"' -e "print((function() $2 end)())" ;;
  *) '"'$lua'"' -e "print((function() $2 end)())" ;;
esac'

home() {
  [ -z "${TIMES:-}" ] || echo "$SECONDS s: $1"
  H="$scratch/$1"; init="$H/.hammerspoon/init.lua"; FAKE="$H/fake"
  mkdir -p "$H/.hammerspoon" "$FAKE"; echo true > "$FAKE/ax"
}
run() { HOME="$H" FAKE="$FAKE" PATH="$bin:$PATH" HAMMERSPOON_APP="$app" SETUP_WAIT_SECONDS=2 "$repo/$1" > "$H/$1.out" 2>&1; }
is() { # name, got, wanted
  tests=$((tests + 1))
  if [ "$2" != "$3" ]; then failed=$((failed + 1)); echo "not ok - $1: got [$2], wanted [$3]"; fi
}
same() { cmp -s "$2" "$3"; is "$1" $? 0; }
has() { grep -qF -- "$2" "$3"; is "$1" $? 0; }

home fresh; rmdir "$H/.hammerspoon"
run setup.sh; is "no config: succeeds" $? 0
is "no config: init.lua" "$(cat "$init")" "$line"
is "no config: symlink" "$(readlink "$H/.hammerspoon/clipboard-manager")" "$repo/clipboard-manager"
has "not running: first started with a configuration of our own" "-MJConfigFile" "$FAKE/opened"
is "not running: then started as usual" "$(tail -1 "$FAKE/opened")" "-g -a $app"
run setup.sh; is "again: succeeds" $? 0
is "again: still one line" "$(cat "$init")" "$line"
is "again: no error of a tool shows" "$(grep -E "^[a-z]+: " "$H/setup.sh.out")" ""
[ -e "$FAKE/reloaded" ]; is "running: reloaded, not restarted" $? 0
[ -e "$repo/clipboard-manager/clipboard-manager" ]; is "again: no link inside the module" $? 1
run uninstall.sh; is "uninstall: succeeds" $? 0
is "uninstall: init.lua is empty" "$(wc -c < "$init" | tr -d ' ')" 0
[ -L "$H/.hammerspoon/clipboard-manager" ]; is "uninstall: no symlink" $? 1
run uninstall.sh; is "uninstall again: succeeds" $? 0

home grant; echo false > "$FAKE/ax"
run setup.sh; is "no permission yet: waits for it, then succeeds" $? 0
has "no permission yet: opens the right settings pane" "Privacy_Accessibility" "$FAKE/opened"
has "no permission yet: says what to turn on" "turn on Hammerspoon" "$H/setup.sh.out"

home noipc; touch "$FAKE/running" "$FAKE/noipc"
run setup.sh; is "running without hs.ipc: waits until it is quit, then succeeds" $? 0
has "running without hs.ipc: asks to quit it" "Please quit it" "$H/setup.sh.out"

home broken; touch "$FAKE/broken"; printf 'x = 1\n' > "$init"
run setup.sh; is "Hammerspoon does not start: fails" $? 1
is "Hammerspoon does not start: init.lua untouched" "$(cat "$init")" "x = 1"

home "a space"; printf 'x = 1' > "$init"
run setup.sh; is "no last newline: not glued" "$(cat "$init")" "x = 1
$line"

home dotfiles; printf 'a = 1\n\nb = 2\n\n\n' > "$H/real.lua"; cp "$H/real.lua" "$H/before"; ln -s "$H/real.lua" "$init"
run setup.sh; run uninstall.sh
[ -L "$init" ]; is "a symlinked init.lua stays one" $? 0
same "init.lua is as it was, blank lines at the end included" "$H/before" "$H/real.lua"

n=0
for ending in 'return t -- done' $'return {\n  a = 1,\n}' $'return t --[[ the\nend ]]'; do
  n=$((n + 1)); home "return$n"; printf 'local t = {}\n%s\n' "$ending" > "$init"; cp "$init" "$H/before"
  run setup.sh; is "final return $n: succeeds" $? 0
  is "final return $n: the line goes first" "$(head -1 "$init")" "$line"
  "$lua" -e "assert(loadfile('$init'))" 2> /dev/null; is "final return $n: init.lua compiles" $? 0
  run uninstall.sh; same "final return $n: uninstall restores it" "$H/before" "$init"
done

home syntax; printf 'x = = 1\n' > "$init"; cp "$init" "$H/before"
run setup.sh; is "a broken init.lua: fails" $? 1
same "a broken init.lua: untouched" "$H/before" "$init"

home twice; printf '%s\nx = 1\n%s\nrequire "clipboard-manager" -- again\ny = 2\n' "$line" "$line" > "$init"
run setup.sh; is "several lines: one stays" "$(cat "$init")" "$line
x = 1
y = 2"

home own; printf "local clips = require('clipboard-manager')\n-- %s\nx = 1" "$line" > "$init"; cp "$init" "$H/before"
run setup.sh; same "a line of the user's own: untouched" "$H/before" "$init"

home both; printf '%s\nlocal cm = require("clipboard-manager")\ncm.status()\n' "$line" > "$init"
cp "$init" "$H/before"; run setup.sh; same "a line, then one into a local: both stay" "$H/before" "$init"
printf 'local cm = require("clipboard-manager")\n%s\n' "$line" > "$init"
run setup.sh; is "one into a local, then a line: the local stays" "$(cat "$init")" 'local cm = require("clipboard-manager")'

home comment; printf -- '--[[\n%s\n]]\nx = 1\n%s\ns = [[\n%s\n]]\n' "$line" "$line" "$line" > "$init"; cp "$init" "$H/before"
run setup.sh; same "lines in a comment and in a string are not counted, nor touched" "$H/before" "$init"

home inside; printf 'function f()\n  %s\nend\n' "$line" > "$init"
run setup.sh; is "a line in a function does not count" "$(cat "$init")" "function f()
  $line
end
$line"

home lossy; printf 'x = 1\n%s\n--[[\n%s\n]]\n%s\n' "$line" "$line" "$line" > "$init"; touch "$FAKE/lossy"
run setup.sh; is "lost replies: asked again" "$(cat "$init")" "x = 1
$line
--[[
$line
]]"

home lost; printf '%s\n%s\n' "$line" "$line" > "$init"; cp "$init" "$H/before"; touch "$FAKE/silent"
run setup.sh; is "no replies: fails" $? 1
same "no replies: init.lua untouched" "$H/before" "$init"
[ -e "$FAKE/running" ]; is "a failure does not leave Hammerspoon on the temporary configuration" $? 1

home full; printf 'x = 1\n' > "$init"; cp "$init" "$H/before"; touch "$FAKE/full"
run setup.sh; is "a full disk: setup fails" $? 1
same "a full disk: init.lua untouched" "$H/before" "$init"
printf 'x = 1\n%s\n' "$line" > "$init"; cp /dev/null "$H/x"; cat "$init" > "$H/before"
run uninstall.sh; is "a full disk: uninstall fails" $? 1
same "a full disk: uninstall leaves init.lua" "$H/before" "$init"
is "a full disk: no copies left behind" "$(ls "$H/.hammerspoon")" "clipboard-manager
init.lua"

home mute; echo false > "$FAKE/ax"; touch "$FAKE/mute"
run setup.sh; is "no answer while waiting for the permission: gives up" $? 1
has "no answer while waiting for the permission: says so" "stopped answering" "$H/setup.sh.out"

[ -e "$FAKE/running" ]; is "no answer: our own Hammerspoon is quit" $? 1
home restart; echo false > "$FAKE/ax"; touch "$FAKE/mute" "$FAKE/restart"
run setup.sh; [ -e "$FAKE/running" ]; is "the user restarted Hammerspoon meanwhile: theirs is left running" $? 0

home deaf; touch "$FAKE/running" "$FAKE/deaf"
run setup.sh; is "a lost reload request is not a success" $? 1

n=0
for form in 'require "clipboard-manager"' "  require('clipboard-manager'); -- clips" $'require("clipboard-manager")\r'; do
  n=$((n + 1)); home "form$n"; printf 'x = 1\n%s\ny = 2\n' "$form" > "$init"; cp "$init" "$H/before"
  run setup.sh; same "another form $n: setup keeps it" "$H/before" "$init"
  run uninstall.sh; is "another form $n: uninstall removes it" "$(cat "$init")" "x = 1
y = 2"
done
home ownuse; printf 'local cm = require("clipboard-manager")\ncm.status()\n' > "$init"; cp "$init" "$H/before"
run setup.sh; run uninstall.sh; is "the user's own use: uninstall stops" $? 1
same "the user's own use: init.lua untouched" "$H/before" "$init"
[ -L "$H/.hammerspoon/clipboard-manager" ]; is "the user's own use: the symlink stays, so init.lua still loads" $? 0
has "the user's own use: names the line" '1:local cm' "$H/uninstall.sh.out"

n=0
for part in $'local cm =\n  require("clipboard-manager")\ncm.status()' $'require("clipboard-manager")\n  .status()' \
    $'f(\n  require("clipboard-manager")\n)' $'local cm = -- the clips\n\n  -- here\n  require("clipboard-manager")' \
    'require [[clipboard-manager]]' 'require [==[clipboard-manager]==]'; do
  n=$((n + 1)); home "part$n"; printf 'x = 1\n%s\n' "$part" > "$init"; cp "$init" "$H/before"
  ln -s "$repo/clipboard-manager" "$H/.hammerspoon/clipboard-manager"
  run uninstall.sh; is "a part of a statement $n: uninstall stops" $? 1
  same "a part of a statement $n: untouched" "$H/before" "$init"
  has "a part of a statement $n: names the line" "clipboard-manager" <(grep -E '^[0-9]+:' "$H/uninstall.sh.out")
done
home around; printf 'local t = {}\n-- clips:\n%s\n\n-- more\nlocal u = {\n}\nif x then\n  %s\nend\n' "$line" "$line" > "$init"
run uninstall.sh; is "whole statements are removed" "$(cat "$init")" $'local t = {}\n-- clips:\n\n-- more\nlocal u = {\n}\nif x then\nend'

home cut; { echo "$line"; for ((i = 0; i < 3000; i++)); do echo "x$i = $i"; done; } > "$init"; cp "$init" "$H/before"
fake "$bin/grep" 'if [ "$1" = -vE ] && [ "${3:-}" = "'"$init"'" ] && [ -f /dev/stdout ]; then /usr/bin/grep "$@" | head -100; exit 2; fi
exec /usr/bin/grep "$@"'
run uninstall.sh; is "a temporary file cut short: uninstall fails" $? 1
same "a temporary file cut short: untouched" "$H/before" "$init"
rm "$bin/grep"

# answers: what is typed at the question about starting at login.
answers() { printf "$1" | SETUP_ASK=1 run setup.sh; }
n=0
for yes in '\n' 'y\n' 'Yes\n'; do
  n=$((n + 1)); home "login$n"; echo false > "$FAKE/login"
  answers "$yes"; is "start at login, yes $n: succeeds" $? 0
  is "start at login, yes $n: turned on" "$(cat "$FAKE/login")" true
  has "start at login, yes $n: says so" "now starts at login" "$H/setup.sh.out"
done
n=0
for no in 'n\n' 'No\n' 'what?\n' ''; do
  n=$((n + 1)); home "nologin$n"; echo false > "$FAKE/login"
  answers "$no"; is "start at login, no $n: succeeds" $? 0
  [ -e "$FAKE/loginset" ]; is "start at login, no $n: not touched" $? 1
  has "start at login, no $n: says how to do it by hand" "To have it after a restart, turn on" "$H/setup.sh.out"
done
home unattended; echo false > "$FAKE/login"
run setup.sh < /dev/null; is "start at login, no terminal: does not ask, succeeds" $? 0
[ -e "$FAKE/loginset" ]; is "start at login, no terminal: not touched" $? 1
home refused; echo false > "$FAKE/login"; touch "$FAKE/nologin"
answers 'y\n'; has "start at login, refused: does not claim success" "That did not work" "$H/setup.sh.out"
home already; answers 'n\n'; grep -q "at login?" "$H/setup.sh.out"; is "start at login, on already: not asked" $? 1

home nul; printf 'x = "\0"\n%s\n' "$line" > "$init"; cp "$init" "$H/before"
run setup.sh; run uninstall.sh; same "a NUL byte: untouched" "$H/before" "$init"
home latin1; printf -- '-- caf\351\nx = 1\n' > "$init"; cp "$init" "$H/before"
LC_ALL=en_US.UTF-8 run setup.sh; is "bytes that are not UTF-8: succeeds" $? 0
LC_ALL=en_US.UTF-8 run uninstall.sh; same "bytes that are not UTF-8: as before" "$H/before" "$init"

home elsewhere; mkdir "$H/conf"; echo '~/conf/init.lua' > "$FAKE/mjconfig"
run setup.sh; is "a configuration kept elsewhere: init.lua there" "$(cat "$H/conf/init.lua")" "$line"
[ -L "$H/conf/clipboard-manager" ]; is "a configuration kept elsewhere: symlink there" $? 0
run uninstall.sh; [ -L "$H/conf/clipboard-manager" ]; is "a configuration kept elsewhere: uninstalled there" $? 1

home folder; mkdir "$H/.hammerspoon/clipboard-manager"
run setup.sh; is "a real folder in the way: fails" $? 1
[ -e "$init" ]; is "a real folder in the way: no init.lua" $? 1

echo "setup.test.sh: $tests tests, $failed failed"
[ $failed = 0 ]
