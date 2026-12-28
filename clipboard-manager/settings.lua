-- The settings in force (pure): the decoded ~/.clipboard-manager/config.json -> validated values and problems.
--
-- The file is optional and flat: {"maxMenuClipsCount": 30, ...}. An absent file, an absent key, null and "default"
-- all mean the default; an unknown key is ignored. An invalid value falls back to its default, with a problem.
-- Problems are fixed codes: a raw value is never echoed into logs, alerts or status.
local Settings = {}

Settings.FILE_KEY = "config.json"     -- the problem key when the file itself cannot be used
Settings.DEFAULTS = {
  maxMemorizedClipsCount = 200,
  maxMenuClipsCount = 20,
  keyboardShortcut = "lalt lalt",
  pasteKeyboardShortcut = "ralt ralt",
  logLevel = "info",
}
Settings.KEYS = {"maxMemorizedClipsCount", "maxMenuClipsCount", "keyboardShortcut", "pasteKeyboardShortcut", "logLevel"}
Settings.LEVELS = {error = true, warning = true, info = true, debug = true}
local RANGES = {maxMemorizedClipsCount = {1, 1000}, maxMenuClipsCount = {1, 100}}
Settings.MOST_CLIPS = RANGES.maxMemorizedClipsCount[2]

-- What "Edit settings" writes when there is no file yet: every setting, at its default.
function Settings.template()
  local lines = {}
  for _, key in ipairs(Settings.KEYS) do
    local v = Settings.DEFAULTS[key]
    lines[#lines + 1] = string.format('  "%s": %s', key, type(v) == "string" and ('"' .. v .. '"') or tostring(v))
  end
  return "{\n" .. table.concat(lines, ",\n") .. "\n}\n"
end

local function defaults()
  local values = {}
  for k, v in pairs(Settings.DEFAULTS) do values[k] = v end
  return values
end

local function isIntegral(n)
  return type(n) == "number" and n == n and n == math.floor(n) and n > -math.huge and n < math.huge
end

local function validate(key, raw, parseShortcut)
  if key == "maxMemorizedClipsCount" or key == "maxMenuClipsCount" then
    if type(raw) ~= "number" then return nil, "not-a-number" end
    local range = RANGES[key]
    if not isIntegral(raw) or raw < range[1] or raw > range[2] then return nil, "out-of-range" end
    return math.tointeger(raw)
  elseif key == "keyboardShortcut" or key == "pasteKeyboardShortcut" then
    if type(raw) ~= "string" or #raw < 1 or #raw > 64 then return nil, "not-a-shortcut" end
    local parsed = parseShortcut(raw)
    if not parsed then return nil, "not-a-shortcut" end
    return parsed.canonical
  elseif key == "logLevel" then
    if type(raw) ~= "string" or not Settings.LEVELS[raw] then return nil, "not-a-level" end
    return raw
  end
end

-- doc: the decoded config.json, or nil with failure = "missing" (no file: all defaults, no problem), "unreadable" or
-- "invalid-json". parseShortcut: Shortcut.parse. overlaps: Shortcut.overlaps; two shortcuts that overlap keep the
-- first (keyboardShortcut), and pasteKeyboardShortcut is then absent (unbound), with the problem
-- same-as-keyboardShortcut. shape (optional): json.lua's Json.shape, which tells [] from {}.
-- --> {values = {...}, problems = {{key =, code =}...}, fileFailed = true | nil}
-- fileFailed: the file is there but cannot be used (values are then the defaults; init.lua keeps those in force).
function Settings.normalize(doc, failure, parseShortcut, overlaps, shape)
  if doc == nil and failure == "missing" then
    doc = {}
  elseif type(doc) ~= "table" or (shape and shape(doc) ~= "object") then
    local code = doc == nil and failure or "not-an-object"
    return {values = defaults(), problems = {{key = Settings.FILE_KEY, code = code}}, fileFailed = true}
  end

  local values, problems = defaults(), {}
  for _, key in ipairs(Settings.KEYS) do
    local v = doc[key]
    if v ~= nil and v ~= "default" then
      local ok, code = validate(key, v, parseShortcut)
      if ok == nil then
        problems[#problems + 1] = {key = key, code = code}
      else
        values[key] = ok
      end
    end
  end
  if overlaps(parseShortcut(values.keyboardShortcut), parseShortcut(values.pasteKeyboardShortcut)) then
    values.pasteKeyboardShortcut = nil
    problems[#problems + 1] = {key = "pasteKeyboardShortcut", code = "same-as-keyboardShortcut"}
  end
  table.sort(problems, function(x, y) return x.key < y.key end)
  return {values = values, problems = problems}
end

-- How many clips the history may drop down to: the setting, or MOST_CLIPS when the user's number is not known (the file
-- or the value cannot be used), since the default could be lower than what they set, and dropped clips are gone.
function Settings.clipLimit(settings)
  if settings.fileFailed then return Settings.MOST_CLIPS end
  for _, p in ipairs(settings.problems) do
    if p.key == "maxMemorizedClipsCount" then return Settings.MOST_CLIPS end
  end
  return settings.values.maxMemorizedClipsCount
end

-- --> set of the value keys that differ ({maxMenuClipsCount = true, ...}); a missing side counts as all defaults.
function Settings.changed(old, new)
  local a = old and old.values or Settings.DEFAULTS
  local b = new and new.values or Settings.DEFAULTS
  local out = {}
  for _, key in ipairs(Settings.KEYS) do
    if a[key] ~= b[key] then out[key] = true end
  end
  return out
end

return Settings
