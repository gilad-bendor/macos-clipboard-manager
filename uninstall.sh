#!/bin/bash
# Removes what setup.sh added. Your history and settings in ~/.clipboard-manager/ are kept.
set -euo pipefail

# The same places as setup.sh: Hammerspoon can be told to keep its configuration elsewhere.
init="$(defaults read org.hammerspoon.Hammerspoon MJConfigFile 2> /dev/null || true)"
case "$init" in
  "") init="$HOME/.hammerspoon/init.lua" ;;
  "~/"*) init="$HOME/${init#"~/"}" ;;
esac
link="$(dirname "$init")/clipboard-manager"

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

if [ -f "$init" ]; then
  if has_nul "$init"; then echo "$init is not a plain text file: nothing was changed." >&2; exit 1; fi
  sp='[[:space:]]*'
  bare="^${sp}require${sp}[(]?${sp}[\"']clipboard-manager[\"']${sp}[)]?${sp};?${sp}(--([^[].*)?)?\$"
  new="$(mktemp)"
  trap 'rm -f "$new"' EXIT

  # Lines that cannot simply go. Any other line that loads the module would fail once the symlink is gone, and so stop the
  # whole init.lua; and a line that does nothing but load it may still be a part of a statement around it.
  other="$(grep -nE "require.*([\"']|\[=*\[)clipboard-manager([\"']|\]=*\])" "$init" | grep -vE "^[0-9]+:${bare#^}" |
    grep -vE '^[0-9]+:[[:space:]]*--')" || true
  joined="$(awk -v bare="$bare" '
    /^[[:space:]]*(--.*)?$/ { next }
    {
      starts = $0 ~ /^[[:space:]]*([.:(\[{,=+*\/%^<>~&|"\047)]|-[^-]|(and|or)[^A-Za-z0-9_])/
      if (held != "" && starts) print held
      held = ""
      if ($0 ~ bare && open) print NR ":" $0
      else if ($0 ~ bare) held = NR ":" $0
      code = $0; sub(/[[:space:]]*--.*$/, "", code)
      open = code ~ /([=(\[{,+*\/%^<>~&|.:#-]|(^|[^A-Za-z0-9_])(and|or|not|return|local|in))[[:space:]]*$/
    }' "$init")"
  if [ -n "$other$joined" ]; then
    echo "$init uses the clipboard manager in lines of your own. Remove them, then run this again (nothing was changed):" >&2
    printf '%s\n' "$other" "$joined" | grep . >&2
    exit 1
  fi

  # The file without the line, checked: a full disk can cut it short. grep says 1 when no line is left, which is fine.
  without() { grep -vE "$bare" "$init" || [ $? = 1 ]; }
  if ! without > "$new" || ! without | cmp -s - "$new"; then
    echo "A temporary file could not be written (is the disk full?): nothing was changed." >&2
    exit 1
  fi
  if ! grep -qE "$bare" "$init"; then
    :
  elif replace "$init" "$new"; then
    echo "Removed from $init: the line that loads the clipboard manager"
  else
    echo "$init could not be written (a full disk, or a read-only file?): nothing was changed." >&2
    exit 1
  fi
fi
if [ -L "$link" ]; then
  rm "$link"
  echo "Removed $link"
fi

echo "Now reload Hammerspoon (its menu-bar icon > Reload Config)."
if [ -d "$HOME/.clipboard-manager" ]; then
  echo "Kept: ~/.clipboard-manager/ (your clipboard history, in plain text). Delete it after the reload to forget it."
fi
