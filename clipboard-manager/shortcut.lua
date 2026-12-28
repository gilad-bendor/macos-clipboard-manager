-- The keyboard shortcut grammar (pure). Two forms:
--
-- A chord, "alt+v", "ctrl+alt+v", "cmd+shift+f13": case-insensitive; tokens joined by "+", spaces around them
-- ignored; the last token is the key, the others are modifiers, each at most once, and at least one of cmd, ctrl, alt.
-- Canonical form: lowercase, modifiers in the order ctrl, alt, shift, cmd, then the key. Display: "⌃⌥V".
--
-- A double tap, "lalt lalt", "rcmd rcmd", "alt alt": the same modifier key twice, separated by a space (VS Code's
-- sequence style). A side prefix l/r (or left-/right-) names one physical key; none means either key (the same one
-- twice). Canonical form: "lalt lalt", "alt alt"; display: "left ⌥⌥", "⌥⌥". Mixed sides, different modifiers or
-- anything else are invalid. Double taps are seen by a flagsChanged event tap (doubletap.lua), which macOS keeps
-- delivering under secure input, when it withholds ⌥-only chords.
-- The vectors: tests/shortcut-cases.txt.
local Shortcut = {}

Shortcut.DEFAULT = "lalt lalt"
Shortcut.PASTE_DEFAULT = "ralt ralt"

local MODIFIERS = {
  cmd = "cmd", command = "cmd", ["⌘"] = "cmd",
  ctrl = "ctrl", control = "ctrl", ["⌃"] = "ctrl",
  alt = "alt", option = "alt", opt = "alt", ["⌥"] = "alt",
  shift = "shift", ["⇧"] = "shift",
}
local ORDER = {"ctrl", "alt", "shift", "cmd"}
local SYMBOL = {ctrl = "⌃", alt = "⌥", shift = "⇧", cmd = "⌘"}

-- Key names as hs.keycodes.map spells them.
local KEYS = {space = "Space"}
for c = string.byte("a"), string.byte("z") do KEYS[string.char(c)] = string.char(c):upper() end
for d = 0, 9 do KEYS[tostring(d)] = tostring(d) end
for n = 1, 20 do KEYS["f" .. n] = "F" .. n end
for _, s in ipairs({"`", "-", "=", "[", "]", "\\", ";", "'", ",", ".", "/"}) do KEYS[s] = s end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local SIDE_PREFIXES = {{"left-", "left"}, {"right-", "right"}, {"l", "left"}, {"r", "right"}}
local SIDE_LETTER = {left = "l", right = "r"}
local SIDE_WORD = {left = "left ", right = "right "}

-- "lalt" -> "alt", "left"; "option" -> "alt", nil; anything else -> nil
local function tapToken(token)
  if MODIFIERS[token] then return MODIFIERS[token], nil end
  for _, p in ipairs(SIDE_PREFIXES) do
    if token:sub(1, #p[1]) == p[1] and MODIFIERS[token:sub(#p[1] + 1)] then
      return MODIFIERS[token:sub(#p[1] + 1)], p[2]
    end
  end
end

local function parseDoubleTap(a, b)
  local classA, sideA = tapToken(a)
  local classB, sideB = tapToken(b)
  if not (classA and classB) then return nil, "not-a-double-tap" end
  if classA ~= classB or sideA ~= sideB then return nil, "mixed-double-tap" end
  local word = (sideA and SIDE_LETTER[sideA] or "") .. classA
  return {
    kind = "double",
    class = classA,
    side = sideA,
    canonical = word .. " " .. word,
    display = (sideA and SIDE_WORD[sideA] or "") .. SYMBOL[classA] .. SYMBOL[classA],
  }
end

-- --> a chord {kind = "chord", mods = {"ctrl","alt"}, key = "v", canonical = "ctrl+alt+v", display = "⌃⌥V"}
--     | a double tap {kind = "double", class = "alt", side = "left" | "right" | nil, canonical, display}
--     | nil, code
-- Codes: not-a-string, needs-a-modifier, unknown-key, unknown-modifier, duplicate-modifier, needs-cmd-ctrl-or-alt,
-- not-a-double-tap, mixed-double-tap.
function Shortcut.parse(spec)
  if type(spec) ~= "string" then return nil, "not-a-string" end
  if not spec:find("+", 1, true) then
    local words = {}
    for w in spec:lower():gmatch("%S+") do words[#words + 1] = w end
    if #words == 2 then return parseDoubleTap(words[1], words[2]) end
    if #words > 2 then return nil, "not-a-double-tap" end
  end
  local tokens = {}
  for token in (spec:lower() .. "+"):gmatch("([^+]*)%+") do tokens[#tokens + 1] = trim(token) end
  if #tokens < 2 then return nil, "needs-a-modifier" end
  local key = tokens[#tokens]
  if not KEYS[key] then return nil, "unknown-key" end
  local seen = {}
  for i = 1, #tokens - 1 do
    local mod = MODIFIERS[tokens[i]]
    if not mod then return nil, "unknown-modifier" end
    if seen[mod] then return nil, "duplicate-modifier" end
    seen[mod] = true
  end
  if not (seen.cmd or seen.ctrl or seen.alt) then return nil, "needs-cmd-ctrl-or-alt" end
  local mods, symbols = {}, {}
  for _, mod in ipairs(ORDER) do
    if seen[mod] then
      mods[#mods + 1] = mod
      symbols[#symbols + 1] = SYMBOL[mod]
    end
  end
  local parts = {table.unpack(mods)}
  parts[#parts + 1] = key
  return {
    kind = "chord",
    mods = mods,
    key = key,
    canonical = table.concat(parts, "+"),
    display = table.concat(symbols) .. KEYS[key],
  }
end

-- Whether two parsed shortcuts would fire on the same keys: the same chord, or double taps of the same modifier
-- whose keys meet ("alt alt" meets "lalt lalt").
function Shortcut.overlaps(a, b)
  if not (a and b) or a.kind ~= b.kind then return false end
  if a.kind == "chord" then return a.canonical == b.canonical end
  return a.class == b.class and (a.side == nil or b.side == nil or a.side == b.side)
end

-- A chord whose only modifiers are ⌥ (and ⇧): macOS withholds it while a process holds secure input.
function Shortcut.isOptionOnly(parsed)
  if not parsed or parsed.kind ~= "chord" then return false end
  for _, m in ipairs(parsed.mods) do
    if m ~= "alt" and m ~= "shift" then return false end
  end
  return true
end

return Shortcut
