# macOS clipboard manager

A clipboard history for macOS, built on [Hammerspoon](https://www.hammerspoon.org/). It remembers the text you copy,
and lets you search it and paste it again from the keyboard.

- **Tap left ⌥ (Option) twice**: search your history; Enter puts the clip on the clipboard.
- **Tap right ⌥ twice**: the same list, and Enter also pastes the clip into the app you were in.
- **📋 in the menu bar**: recent clips, pause, clear, settings, and any problem it has.

Everything stays on your Mac. Copies that password managers mark as concealed are never read.

## Install

```sh
brew install --cask hammerspoon        # if you do not have it yet
git clone https://github.com/gilad-bendor/macos-clipboard-manager.git
cd macos-clipboard-manager
./setup.sh
```

`setup.sh` does the rest, and is safe to run again at any time:

1. It checks that Hammerspoon is allowed in **System Settings › Privacy & Security › Accessibility**, which the double taps
   and pasting need. If it is not, it opens that page, tells you what to turn on, and waits until you have.
2. It makes sure that `~/.hammerspoon/init.lua` has one line, `require("clipboard-manager")`. That name is a symlink beside
   `init.lua` to this folder, so keep the folder where it is; if you move it, run `./setup.sh` again.
3. It loads the clipboard manager, and checks that it runs.
4. If Hammerspoon does not start at login, it asks whether it should: without that, the clipboard manager is gone after a
   restart. You can change this at any time in Hammerspoon's preferences (**Launch Hammerspoon at login**).

**Update**: `git pull`, then Hammerspoon's menu-bar icon › **Reload Config**. **Uninstall**: `./uninstall.sh`, then Reload
Config. If your `init.lua` uses the module in lines of your own, it names them for you to remove first.

If you use another clipboard manager, quit it, so that the two do not both record your copies or compete for shortcuts.

## Using it

- **Copy as usual.** Only plain text is kept (a rich copy is kept as its text). Copying the same text again moves it to
  the top.
- **In the list**: type to filter (upper and lower case alike, anywhere in the whole text), ↑/↓ and Enter to pick, or
  ⌘1–⌘9 for the numbered rows. Esc closes it. The other shortcut switches an open list between copying and pasting.
- **Right-click** a row to delete that clip at once.
- **Pause capture** in the menu stops recording until you resume, even across restarts. **Clear history…** forgets
  everything.
- 📋⏸ means paused; a ⚠ means a problem, which the menu names at its top.

## Settings

All optional, in `~/.clipboard-manager/config.json`. The easiest way: 📋 › **Edit settings**, which creates the
file with the defaults. Changes apply about 2 seconds after you save, with no reload.

```json
{
  "maxMemorizedClipsCount": 200,
  "maxMenuClipsCount": 20,
  "keyboardShortcut": "lalt lalt",
  "pasteKeyboardShortcut": "ralt ralt",
  "logLevel": "info"
}
```

| Setting | |
|---|---|
| `maxMemorizedClipsCount` | How many clips are remembered, 1–1000. Lowering it drops the oldest, after about 30 seconds. |
| `maxMenuClipsCount` | How many are listed before you type, 1–100. A search looks through all of them. |
| `keyboardShortcut` | Opens the list to copy. |
| `pasteKeyboardShortcut` | Opens the list to copy and paste. |
| `logLevel` | `error`, `warning`, `info` or `debug`. The text of clips is never logged. |

An invalid value falls back to its default, with a ⚠. A file that is not valid JSON changes nothing until it is fixed (the
defaults apply if Hammerspoon starts with one). Neither ever drops clips.

A shortcut is one of:

- **A double tap** of a modifier key, written twice: `lalt lalt`, `ralt ralt`, `lcmd lcmd`, `rctrl rctrl`,
  `lshift lshift`; without `l`/`r`, either side counts: `alt alt`.
- **A key combination**: `ctrl+alt+v`, `cmd+shift+f13`. Modifiers: `cmd`, `ctrl`, `alt` (or `option`), `shift`, with at
  least one of the first three. Keys: `a`–`z`, `0`–`9`, `f1`–`f20`, `space`, and `` ` - = [ ] \ ; ' , . / ``.

Avoid combinations with only ⌥ (such as `alt+v`): macOS blocks them while any app has a secure input field active. Only
modifier keys are watched, so a double tap also fires when you press the same modifier twice quickly for something else:
⌘C ⌘V, or ⌥← ⌥←. If that happens to you, use a key combination.

## Privacy

- The history is **plain text** on your disk, in `~/.clipboard-manager/history.json`, readable only by your user. It is
  included in your backups (Time Machine).
- Copies marked concealed or transient (1Password, KeePassXC and others mark them) are skipped unread (a copy is looked at
  0.2 seconds after it appears, so that the mark is there). A password you
  copy from a place that does not mark it **is** recorded: right-click deletes it.
- The double taps are seen by watching modifier keys only. What you type is never seen.
- Nothing is sent anywhere.
- It loads Hammerspoon's `hs.ipc`, which lets programs of your own user talk to Hammerspoon (`setup.sh` and the `hs` command
  use it).

Limits: 256 KB per clip (a larger copy shows a notice and is not kept), 16 MB for the whole history.

## Troubleshooting

- **No 📋**: open the Hammerspoon console (its menu-bar icon › Console…) and look for an error. Check that
  `~/.hammerspoon/init.lua` has the `require("clipboard-manager")` line, and Reload Config. On a crowded menu bar, macOS
  may be hiding the icon.
- **📋⚠**: click it; the problem is at the top of the menu.
- **The list closes as soon as it opens, or another window comes up**: another app uses the same double tap. The Claude
  desktop app, for one, can open on a double tap of ⌥. Change the shortcut there or here (Settings, above).
- **The shortcuts do nothing**: check the Accessibility permission. If it is already on, turn it off and on again.
- **It copies but does not paste**: the same permission; or the app did not come back to the front within a second. The
  clip is on the clipboard, so ⌘V works.
- **Nothing is recorded**: is it paused? 📋 › Debug › **Show status in the Hammerspoon console** counts what was
  skipped, and why.
- **The log**: `~/.clipboard-manager/clipboard-manager.log`.

## Development

[CLAUDE.md](./CLAUDE.md) describes the code, its rules and how to test it. `tests/run.sh` runs the unit tests (it needs
`brew install lua`).

## License

[MIT](./LICENSE). `clipboard-manager/casefold_data.lua` is derived from the Unicode Character Database, © Unicode, Inc.,
under the [Unicode License v3](./LICENSE-UNICODE.txt).
