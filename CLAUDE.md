# macOS clipboard manager: notes for Claude

A clipboard history as a Hammerspoon module, in Lua. [README.md](./README.md) is the user's guide: what it does, its
settings and files. This file is for whoever changes the code.

## Status

Checked live on 2026-12-28 with Hammerspoon 1.1.1 on macOS 27.2: the steps below with synthetic events,
except those marked *(by hand)*, Clear history (step 8), and an Electron app (step 4; Chrome was tried). Repeat the check after a change to `platform.lua`, `picker.lua`, `shortcuts.lua` or `capture.lua`.

## The live check

Ask the user before you install: it changes their `~/.hammerspoon/init.lua`, and starts recording their clipboard. Some
steps need their hands (key taps, the Accessibility permission): ask for those a few at a time.

```sh
tests/run.sh          # needs: brew install lua
./setup.sh            # guides the user through the Accessibility permission
HS=/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs
$HS -c 'local m = package.loaded["clipboard-manager"]; return m and m.status() or "not loaded"'
```

`hs` works only once Hammerspoon runs with `hs.ipc` loaded, which this module does at load. If it says it cannot reach
the port, read the Hammerspoon console instead. Then check:

1. `status()` says `running`, both shortcuts `bound, active`, and no problems; 📋 has no ⚠.
2. Inside Hammerspoon's own Lua and JSON codec: the `compile`, `parity` and `sizes` checks, by the commands in the header
   of `tests/hammerspoon-check.lua` (read-only).
3. Copy some text: within 1 s it is in the menu; within about 2 s more in `~/.clipboard-manager/history.json`. The
   folder is `drwx------`, the files `-rw-------`.
4. *(By hand)* Left ⌥⌥ opens the list, ↑/↓ move in it, a search finds a clip by a word in its middle, Enter copies. Right ⌥⌥ pastes into the app in
   front. Try a native app, a browser and an Electron app. Each shortcut switches the other's open list.
5. *(By hand)* Right-click deletes a row. A menu click on a clip copies, and never pastes.
6. 📋 › Edit settings creates `config.json` with the defaults and opens it. Set `maxMenuClipsCount` to 3:
   applied within about 2 s. Break the JSON: ⚠, and the settings stay. Fix it: the ⚠ goes. Try a chord, `ctrl+alt+v`.
7. *(By hand; done with a synthetic marked copy)* Copy a password from a password manager: `status()` counts it under `concealed`, and it is not in the list.
8. Pause, then Reload Config: still paused, the history still there. Resume. Clear history… asks, then empties it.
9. *(By hand; done with a simulated refusal)* Without Accessibility: ⚠ naming it, and the menu still works.
10. `./uninstall.sh`, Reload Config: no 📋, no error in the console, `init.lua` as it was before.

## Layout

```
clipboard-manager/    the module, what Hammerspoon loads
  init.lua              lifecycle (transactional start, idempotent stop), the one 0.5-s tick, settings, the public API
  settings.lua          config.json -> validated values and problems
  capture.lua           one poll: change count -> capture_policy.lua (types first) -> one read -> history.lua
  history.lua           the list in memory: most recent first, dedupe, size budget, search
  persistence.lua       history.json: load (a corrupt file is set aside), save (atomic, 0600), purge of copies
  picker.lua            the list window (hs.chooser): copy or paste mode, right-click delete, the guarded paste
  menu.lua              the menu-bar item
  shortcuts.lua         the two shortcuts: hotkey.lua (chords) and doubletap.lua (one modifier-keys event tap)
  shortcut.lua          the grammar of a shortcut setting
  platform.lua          every effect on the machine: hs.*, files, processes, the clock
  json.lua, fold.lua, casefold_data.lua (generated), rows.lua, log.lua
setup.sh, uninstall.sh
tests/run.sh          every unit suite; one suite: lua tests/history.test.lua
tests/setup.test.sh   setup.sh and uninstall.sh against scratch homes and a stand-in Hammerspoon
tests/fake_hs.lua     the fake Hammerspoon: an in-memory file system and a manual clock
tests/hammerspoon-check.lua   read-only checks to run inside the real Hammerspoon
tools/generate-casefold.lua   regenerates casefold_data.lua from Unicode's CaseFolding.txt
```

Pure modules (no `hs`): history, fold, capture_policy, shortcut, doubletap, rows, settings, persistence, json. The others
get their dependencies as arguments, and only `init.lua` requires siblings.

## Rules to keep

Privacy:
- Never log, alert or show in `status()` the text of a clip, or a raw setting value: only sizes, counts and codes.
- The change count grows when an app clears the pasteboard, not when it then adds the text or a marker: a new copy is left
  alone until its types have stood still for 0.2 s, and they are checked again after the one read (`capture.lua`).
- Never read the pasteboard before its types are checked. No types at all means unknown: skip it.
- The event tap listens to `flagsChanged` only, never `keyDown` or `keyUp`, and never consumes an event.
- The history and the log are `0600`, in a `0700` folder. Clear says honestly what it could not remove.

Never lose the history:
- Clips are dropped only for a limit the user is known to have set (or the default, when the settings file was read and
  sets none), once it has stood for 30 s (`applyClipLimit`).
- A file that is unreadable, too large or from a newer schema is never overwritten: saving is blocked, with ⚠. A corrupt
  one is renamed aside first. A change of the file's format raises `Persistence.SCHEMA`, and must read the old one.

Never damage the user's `init.lua` (`setup.sh`, `uninstall.sh`):
- Only lines that do nothing but load the module are removed; a line that puts it into a local variable, or is a part of a
  longer statement, is the user's.
- Decide only by a definite answer from Hammerspoon: a lost reply is not a "no".
- Write a copy beside it, compare, then rename: a full disk must leave the old file.

Hammerspoon (each of these was learned the hard way):
- Loading never raises: an error here must not break the rest of the user's `init.lua`.
- Keep every `hs` object (timer, tap, menu, task) referenced from the module's state, or it is garbage-collected.
- `hs.eventtap:start()` returns the tap even when macOS refused it: only `isEnabled()` tells. macOS also disables taps
  that are slow; the 2-s check restarts them.
- Never use `hs.hotkey.assignable`: it leaks a hotkey. Delete hotkeys, do not only disable them.
- Chain `hs.shutdownCallback`, never replace it, and print nothing in it: a print forwarded to an exiting `hs` command
  can crash Hammerspoon.
- `hs.json.decode` is slow (about half a second for 1,000 clips) and loses `null` and `[]` versus `{}`, so files are read
  by `json.lua`. `hs.json.write` changes a NUL character, so a text holding one is not kept.
- `hs` without `-a` opens a dialog, and hangs, when Hammerspoon is not running; its reply can also get lost. In scripts:
  `hs -a -q -t 5 -c "..." < /dev/null`, with a time limit.
- `hs.eventtap.keyStroke({"cmd"}, ...)` leaves ⌘ set on later synthetic modifier events: a test that then posts a double tap
  fails for that reason. Post a ⌘ release first.
- In `hs -c`, use `package.loaded["clipboard-manager"]`, never `require`: that would load it where it is not loaded.

Code:
- Lua 5.4 (Hammerspoon's), kept runnable by 5.5 too: do not assign to a `for` loop variable. No globals: the test
  harness fails on one.
- A fix or a feature comes with a test in the matching `tests/*.test.lua`; `tests/run.sh` passes before a commit. After a
  change that touches `hs` calls, also Reload Config and look at `status()`: the fake cannot prove the real behaviour.
- A user-visible change updates README.md. A release raises `VERSION` in `init.lua`.

## Debugging

```sh
$HS -c 'return package.loaded["clipboard-manager"].statusJson()'             # everything, with the last 50 log lines
$HS -c 'return package.loaded["clipboard-manager"].setLogLevel("debug")'     # until logLevel changes, or a reload
$HS -c 'hs.reload()'                                                         # load changed code
tail -f ~/.clipboard-manager/clipboard-manager.log
```

The public API, for `hs -c`: `start()`, `stop()`, `show("copy" | "paste")`, `pause()`, `resume()`, `pick(id)`,
`delete(id)`, `clear({confirm = false})`, `reloadSettings()`, `status()`, `statusJson()`, `setLogLevel(level)`.

## Open points

- Text only. Images, files and rich text are not kept; pinned clips do not exist.
