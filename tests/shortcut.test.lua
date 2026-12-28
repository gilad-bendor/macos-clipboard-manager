local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Shortcut = T.require("shortcut")

T.test("every vector of shortcut-cases.txt", function()
  local n = 0
  for line in T.readFile(T.HERE .. "/shortcut-cases.txt"):gmatch("[^\n]+") do
    if not line:match("^%s*#") and line:find("%S") then
      local input, want = line:match("^(.-)%s+=>%s+(.-)%s*$")
      T.ok(input, "malformed vector line: " .. line)
      input = input:match("^%s*(.-)%s*$")
      local parsed, code = Shortcut.parse(input)
      if want == "invalid" then
        T.eq(parsed, nil, "input " .. input)
        T.ok(type(code) == "string", "a code for " .. input)
      else
        T.ok(parsed, "input " .. input .. " (" .. tostring(code) .. ")")
        T.eq(parsed.canonical, want, "input " .. input)
      end
      n = n + 1
    end
  end
  T.ok(n >= 55, "the vectors were read")
end)

T.test("display: modifier symbols in canonical order, then the key upper-cased", function()
  T.eq(Shortcut.parse("alt+v").display, "⌥V")
  T.eq(Shortcut.parse("cmd+ctrl+alt+shift+f13").display, "⌃⌥⇧⌘F13")
  T.eq(Shortcut.parse("option+space").display, "⌥Space")
  T.eq(Shortcut.parse("ctrl+/").display, "⌃/")
end)

T.test("mods are hs.hotkey names, and the key an hs.keycodes.map name", function()
  local p = Shortcut.parse("Command + Option + V")
  T.eq(p.mods, {"alt", "cmd"})
  T.eq(p.key, "v")
  T.eq(Shortcut.parse("⌃+⌥+f20").mods, {"ctrl", "alt"})
end)

T.test("double taps: kind, class, side; display names the side", function()
  local p = Shortcut.parse("lalt lalt")
  T.eq({p.kind, p.class, p.side, p.display}, {"double", "alt", "left", "left ⌥⌥"})
  T.eq(Shortcut.parse("rcmd rcmd").display, "right ⌘⌘")
  T.eq(Shortcut.parse("ctrl ctrl").display, "⌃⌃")
  T.eq(Shortcut.parse("ctrl ctrl").side, nil)
  T.eq(Shortcut.parse("alt+v").kind, "chord")
  T.eq(Shortcut.parse(Shortcut.DEFAULT).canonical, "lalt lalt")
  T.eq(Shortcut.parse(Shortcut.PASTE_DEFAULT).canonical, "ralt ralt")
end)

T.test("overlaps: the same chord, or double taps of the same modifier whose keys meet", function()
  local function o(a, b) return Shortcut.overlaps(Shortcut.parse(a), Shortcut.parse(b)) end
  T.ok(o("lalt lalt", "lalt lalt"))
  T.ok(o("alt alt", "lalt lalt"))
  T.ok(o("ralt ralt", "alt alt"))
  T.ok(o("ctrl+alt+v", "alt+control+v"))
  T.no(o("lalt lalt", "ralt ralt"))
  T.no(o("alt alt", "cmd cmd"))
  T.no(o("alt+v", "lalt lalt"))
  T.no(o("alt+v", "alt+c"))
  T.no(Shortcut.overlaps(nil, Shortcut.parse("alt+v")))
end)

T.test("isOptionOnly: chords whose only modifiers are ⌥ (and ⇧)", function()
  T.ok(Shortcut.isOptionOnly(Shortcut.parse("alt+v")))
  T.ok(Shortcut.isOptionOnly(Shortcut.parse("alt+shift+v")))
  T.no(Shortcut.isOptionOnly(Shortcut.parse("ctrl+alt+v")))
  T.no(Shortcut.isOptionOnly(Shortcut.parse("cmd+alt+v")))
  T.no(Shortcut.isOptionOnly(Shortcut.parse("lalt lalt")))
  T.no(Shortcut.isOptionOnly(nil))
end)

T.test("reasons are fixed codes", function()
  T.eq(select(2, Shortcut.parse(nil)), "not-a-string")
  T.eq(select(2, Shortcut.parse("v")), "needs-a-modifier")
  T.eq(select(2, Shortcut.parse("alt+vv")), "unknown-key")
  T.eq(select(2, Shortcut.parse("hyper+v")), "unknown-modifier")
  T.eq(select(2, Shortcut.parse("alt+opt+v")), "duplicate-modifier")
  T.eq(select(2, Shortcut.parse("shift+v")), "needs-cmd-ctrl-or-alt")
  T.eq(select(2, Shortcut.parse("alt v")), "not-a-double-tap")
  T.eq(select(2, Shortcut.parse("lalt ralt")), "mixed-double-tap")
  T.eq(select(2, Shortcut.parse("alt cmd")), "mixed-double-tap")
end)

T.run()
