local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Settings = T.require("settings")
local Json = T.require("json")
local Shortcut = T.require("shortcut")
local DEFAULTS = {maxMemorizedClipsCount = 200, maxMenuClipsCount = 20, keyboardShortcut = "lalt lalt",
                  pasteKeyboardShortcut = "ralt ralt", logLevel = "info"}

local function read(values) return Settings.normalize(values, nil, Shortcut.parse, Shortcut.overlaps) end
-- As init.lua reads the file's text.
local function fromText(text)
  local doc = Json.decode(text)
  return Settings.normalize(doc, doc == nil and "invalid-json" or nil, Shortcut.parse, Shortcut.overlaps, Json.shape)
end

T.test("no file: all defaults, no problem", function()
  local r = Settings.normalize(nil, "missing", Shortcut.parse, Shortcut.overlaps, Json.shape)
  T.eq(r, {values = DEFAULTS, problems = {}})
end)

T.test("a file that cannot be used: defaults, fileFailed and one code", function()
  local r = Settings.normalize(nil, "unreadable", Shortcut.parse, Shortcut.overlaps, Json.shape)
  T.eq(r, {values = DEFAULTS, problems = {{key = "config.json", code = "unreadable"}}, fileFailed = true})
  for text, code in pairs({["{"] = "invalid-json", [""] = "invalid-json", ["[]"] = "not-an-object",
                           ["[null]"] = "not-an-object", ['"x"'] = "not-an-object", ["7"] = "not-an-object"}) do
    r = fromText(text)
    T.ok(r.fileFailed, text)
    T.eq(r.problems, {{key = "config.json", code = code}}, text)
    T.eq(r.values, DEFAULTS, text)
  end
end)

T.test("an empty object and null values are the defaults", function()
  T.eq(fromText("{}"), {values = DEFAULTS, problems = {}})
  T.eq(fromText('{"maxMenuClipsCount": null}'), {values = DEFAULTS, problems = {}})
end)

T.test("the template is valid JSON holding exactly the defaults", function()
  T.eq(Json.decode(Settings.template()), DEFAULTS)
  T.eq(fromText(Settings.template()), {values = DEFAULTS, problems = {}})
end)

T.test("values: default and absent are the defaults; valid ones apply (shortcut canonical)", function()
  T.eq(read({maxMenuClipsCount = "default"}).values, DEFAULTS)
  local r = read({maxMemorizedClipsCount = 1000, maxMenuClipsCount = 1, keyboardShortcut = "Option + Control + V",
                  pasteKeyboardShortcut = "Right-Command  rcmd", logLevel = "debug", futureSetting = 7})
  T.eq(r.values, {maxMemorizedClipsCount = 1000, maxMenuClipsCount = 1, keyboardShortcut = "ctrl+alt+v",
                  pasteKeyboardShortcut = "rcmd rcmd", logLevel = "debug"})
  T.eq(r.problems, {})
  T.eq(math.type(read({maxMenuClipsCount = 9.0}).values.maxMenuClipsCount), "integer")
end)

T.test("each invalid value: its default plus one fixed code", function()
  local cases = {
    {"maxMemorizedClipsCount", "200", "not-a-number"},
    {"maxMemorizedClipsCount", true, "not-a-number"},
    {"maxMemorizedClipsCount", 0, "out-of-range"},
    {"maxMemorizedClipsCount", 1001, "out-of-range"},
    {"maxMemorizedClipsCount", 2.5, "out-of-range"},
    {"maxMenuClipsCount", 101, "out-of-range"},
    {"keyboardShortcut", {}, "not-a-shortcut"},
    {"keyboardShortcut", "nonsense", "not-a-shortcut"},
    {"keyboardShortcut", 5, "not-a-shortcut"},
    {"keyboardShortcut", "", "not-a-shortcut"},
    {"keyboardShortcut", "alt+" .. string.rep(" ", 60) .. "v", "not-a-shortcut"},
    {"keyboardShortcut", "lalt ralt", "not-a-shortcut"},
    {"keyboardShortcut", "alt cmd", "not-a-shortcut"},
    {"pasteKeyboardShortcut", "alt+v alt+v", "not-a-shortcut"},
    {"pasteKeyboardShortcut", "ralt", "not-a-shortcut"},
    {"pasteKeyboardShortcut", true, "not-a-shortcut"},
    {"logLevel", "verbose", "not-a-level"},
  }
  for _, c in ipairs(cases) do
    local r = read({[c[1]] = c[2]})
    T.eq(r.values[c[1]], DEFAULTS[c[1]], c[1] .. " = " .. tostring(c[2]))
    T.eq(r.problems, {{key = c[1], code = c[3]}}, c[1] .. " = " .. tostring(c[2]))
  end
end)

T.test("a raw value never appears in problems; problems are sorted by key", function()
  local marker = "SYNTHETIC-MARKER-7f3a"
  local r = read({keyboardShortcut = marker, logLevel = marker, maxMenuClipsCount = marker,
                  pasteKeyboardShortcut = marker})
  T.no(T.json.encode(r.problems):find(marker, 1, true))
  local keys = {}
  for i, p in ipairs(r.problems) do keys[i] = p.key end
  T.eq(keys, {"keyboardShortcut", "logLevel", "maxMenuClipsCount", "pasteKeyboardShortcut"})
end)

T.test("overlapping shortcuts: the first is kept, the second absent (unbound) with a problem", function()
  for _, pair in ipairs({{"lalt lalt", "lalt lalt"}, {"alt alt", "lalt lalt"}, {"lalt lalt", "option option"},
                         {"ctrl+alt+v", "alt+ctrl+v"}, {"ralt ralt", nil}}) do
    local r = read({keyboardShortcut = pair[1], pasteKeyboardShortcut = pair[2]})
    T.eq(r.values.keyboardShortcut, Shortcut.parse(pair[1]).canonical, pair[1])
    T.eq(r.values.pasteKeyboardShortcut, nil, pair[1])
    T.eq(r.problems, {{key = "pasteKeyboardShortcut", code = "same-as-keyboardShortcut"}}, pair[1])
  end
  for _, pair in ipairs({{"lalt lalt", "ralt ralt"}, {"lalt lalt", "alt+v"}, {"lcmd lcmd", "rcmd rcmd"},
                         {"alt alt", "cmd cmd"}}) do
    local r = read({keyboardShortcut = pair[1], pasteKeyboardShortcut = pair[2]})
    T.eq(r.problems, {}, pair[1] .. " / " .. pair[2])
  end
end)

T.test("changed: the keys whose value differs", function()
  local a = read({})
  local b = read({maxMenuClipsCount = 5, keyboardShortcut = "ctrl+alt+v"})
  T.eq(Settings.changed(a, b), {maxMenuClipsCount = true, keyboardShortcut = true})
  T.eq(Settings.changed(a, read({keyboardShortcut = "left-option lalt"})), {})
  T.eq(Settings.changed(a, read({pasteKeyboardShortcut = "rcmd rcmd"})), {pasteKeyboardShortcut = true})
  T.eq(Settings.changed(nil, a), {})
end)

T.run()
