-- clipboard-manager: a clipboard history for Hammerspoon (the entry point).
--
-- What it is, its settings, files and troubleshooting: README.md, beside this folder.
-- Installed as a symlink, ~/.hammerspoon/clipboard-manager -> this folder, and require("clipboard-manager") in
-- ~/.hammerspoon/init.lua; `require` passes the module name, and siblings are required as NAME .. ".<file stem>".
--
-- Loading never raises: the siblings, the state and the first start run under xpcall, and a failure is logged,
-- alerted once and shown by status(), while the user's init.lua goes on. One 0.5-s tick per Lua state checks the
-- settings every 2 s (config.json) and polls the pasteboard while started.
--
-- From a terminal (package.loaded, so nothing is loaded into a Hammerspoon that does not have it):
--   hs -c 'return package.loaded["clipboard-manager"].status()'
local NAME = ...
if type(NAME) ~= "string" then NAME = "clipboard-manager" end

local M = {NAME = NAME, VERSION = "1.0.0"}
local S = {
  started = false, paused = false, stoppedBecause = nil, lastError = nil,
  settings = nil, settingsKey = nil, history = nil, saver = nil, loadInfo = nil,
  alerted = {}, tickErrors = {}, saveErrors = {}, ticks = 0, disposed = false,
}
M._state = S

local TICK_SECONDS = 0.5
local SETTINGS_EVERY_TICKS = 4
local LOWER_LIMIT_AFTER_SECONDS = 30
local FAILED_TO_START = "failed to start"
local Mods = {}
local P = nil

local function firstLine(err)
  return (tostring(err):match("^[^\n]*"))
end

-- Until log.lua is loaded, problems go to the console.
local log = {
  e = function(fmt, ...) print(NAME .. ": " .. string.format(fmt, ...)) end,
  w = function(fmt, ...) print(NAME .. ": " .. string.format(fmt, ...)) end,
  i = function() end, d = function() end,
  level = function() return "info" end, recent = function() return {} end, setLevel = function() return false end,
}

local function alert(text)
  pcall(function()
    if P then P.alert(text) else hs.alert.show(text, 4) end
  end)
end

local function alertOnce(key, text)
  if S.alerted[key] then return end
  S.alerted[key] = true
  alert(text)
end

-- Runs fn; an error is logged (once per message) and kept as lastError. --> ok
local function guarded(label, fn, ...)
  local ok, err = xpcall(fn, debug.traceback, ...)
  if not ok then
    local first = firstLine(err)
    S.lastError = label .. ": " .. first
    if not S.tickErrors[first] then
      S.tickErrors[first] = true
      log.e("%s failed: %s", label, tostring(err))
    end
  end
  return ok
end

local function values()
  return S.settings and S.settings.values or Mods.Settings.DEFAULTS
end

local function problems()
  local out = {}
  if S.lastError then out[#out + 1] = "error: " .. S.lastError:sub(1, 120) end
  if S.started and S.shortcuts then
    for _, p in ipairs(S.shortcuts:problems()) do out[#out + 1] = p end
  end
  if log.fileProblem and log.fileProblem() then out[#out + 1] = log.fileProblem() end
  if S.saver then
    local st = S.saver:state()
    if st.blocked then
      out[#out + 1] = "saving blocked (" .. st.blocked .. ")"
    elseif st.lastError then
      out[#out + 1] = "saving failed (" .. st.lastError .. ")"
    end
  end
  for _, p in ipairs(S.settings and S.settings.problems or {}) do
    out[#out + 1] = "setting " .. p.key .. ": " .. p.code
  end
  return out
end

local function snapshot()
  local h = S.history
  local sc = S.started and S.shortcuts and S.shortcuts:state() or {}
  return {
    count = h and h:count() or 0,
    paused = S.paused,
    stoppedBecause = S.stoppedBecause,
    canStart = S.settings ~= nil and not S.started,
    problems = problems(),
    shortcuts = {copy = sc.copy or {}, paste = sc.paste or {}},
    version = M.VERSION,
    recent = h and h:list(values().maxMenuClipsCount) or {},
    now = P and P.now() or os.time(),
    evictedByBudget = h and h:evictedByBudget() or 0,
  }
end

local function refreshMenu()
  if S.menu then S.menu:refresh() end
end

local function showStoppedIndicator()
  if S.disposed or S.started or not S.menu then return end
  guarded("menu", function() S.menu:create("stopped") end)
end

local function buildDocument()
  return {schema = Mods.Persistence.SCHEMA, savedAt = P.now(), savedBy = M.VERSION, paused = S.paused,
          clips = S.history:toRecords()}
end

local function onSaveResult(result)
  if result == "saved" or result == "clean" then return end
  if not S.saveErrors[result] then
    S.saveErrors[result] = true
    log.e("saving the history: %s", result)
  end
  refreshMenu()
end

local LOAD_ALERTS = {
  quarantined = "Clipboard manager: the history file could not be read; it was kept aside as %s, and a new history started",
  ["quarantine-failed"] = "Clipboard manager: the history file could not be read nor set aside: saving is off until it is moved away",
  unreadable = "Clipboard manager: the history file could not be read: it is left as it is, and saving is off",
  ["too-large"] = "Clipboard manager: ~/.clipboard-manager/history.json is over 48 MB: it is left as it is and not used, and saving is off until it is moved away",
  ["newer-schema"] = "Clipboard manager: history.json was written by a newer version: it is left as it is, and this version does not save",
}

-- Once per Lua state: a later start() after stop() reuses this history and saver, so a stale disk copy is never
-- read back.
local function loadHistory()
  local started = P.clock()
  -- The history is decoded by json.lua: hs.json.decode costs up to half a second for 1,000 clips (json.lua says why),
  -- and loses null and the container kind, which the envelope check needs.
  local loaded = Mods.Persistence.load(P.historyPath, {fs = P.fs, codec = Mods.Json, stamp = P.stamp})
  local h, p = Mods.History.fromRecords(loaded.records, {
    max = Mods.Settings.MOST_CLIPS, now = P.now, fold = S.fold.fold, isBlank = S.fold.isBlank,
    maxClipBytes = Mods.Policy.MAX_CLIP_BYTES,
  })
  local saver = Mods.Persistence.newSaver(P.historyPath, {
    fs = P.fs, timer = P.timer, now = P.now, clock = P.clock, onResult = onSaveResult,
    ensureDir = function() P.fs.ensureDir700(P.dir) end,
  }, buildDocument)
  if loaded.blocked then
    saver:block(loaded.blocked)
  elseif p.changed then
    S.pendingRewrite = true                              -- saved only once start() succeeds
  end
  S.history, S.saver, S.paused = h, saver, loaded.paused
  S.loadInfo = {notice = loaded.notice, blocked = loaded.blocked, corrupt = loaded.corrupt,
                quarantinedAs = loaded.quarantinedAs, savedBy = loaded.savedBy,
                dropped = p.invalid + p.nul + p.duplicate + p.trimmed, problems = p,
                ms = math.floor((P.clock() - started) * 1000 + 0.5)}
  log.i("history loaded: %d clips (%s), dropped %d, %d ms", h:count(), loaded.notice or "ok", S.loadInfo.dropped,
    S.loadInfo.ms)
  if loaded.notice and LOAD_ALERTS[loaded.notice] then
    log.w("history file: %s%s", loaded.notice, loaded.corrupt and (" (" .. loaded.corrupt .. ")") or "")
    alertOnce("load|" .. loaded.notice, string.format(LOAD_ALERTS[loaded.notice], tostring(loaded.quarantinedAs)))
  end
end

-- Brings the history to S.clipLimit. Dropped clips are gone, so a limit that would drop some must stand for
-- LOWER_LIMIT_AFTER_SECONDS first, in a settings file that can be used: a half-typed number that the editor saved, or a
-- config.json that is away for a moment while it is replaced, drops nothing.
local function applyClipLimit()
  local h = S.history
  if not h then return end
  if h:count() <= S.clipLimit then
    S.lowerAt = nil
    h:setMax(S.clipLimit)
    return
  end
  if S.settings.fileFailed then
    S.lowerAt = nil
    return
  end
  S.lowerAt = S.lowerAt or P.clock() + LOWER_LIMIT_AFTER_SECONDS
  if P.clock() < S.lowerAt then return end
  S.lowerAt = nil
  local dropped = h:setMax(S.clipLimit)
  log.i("%d oldest clips dropped by the lower limit", #dropped)
  if S.started then S.saver:touch() else S.pendingRewrite = true end   -- not started: saved once start() succeeds
  S.picker:historyChanged()
end

-- Transactional: every acquired resource has an undo, and a failure undoes them in reverse.
function M.start()
  if S.disposed then return false, "disposed" end
  if S.started then return true end
  if not S.settings then return false, "not loaded" end
  local undo = {}
  local ok, err = xpcall(function()
    S.menu:delete()                                      -- a stopped indicator, if any
    if not S.history then
      loadHistory()
      applyClipLimit()
    end
    local okDir, code = P.fs.ensureDir700(P.dir)
    if not okDir then log.w("the folder %s could not be prepared (%s)", P.dir, tostring(code)) end
    S.capture:baseline()
    undo[#undo + 1] = function() S.shortcuts:delete() end
    S.shortcuts:apply(values())
    S.menu:create("running")
    undo[#undo + 1] = function() S.menu:delete() end
  end, debug.traceback)
  if not ok then
    for i = #undo, 1, -1 do pcall(undo[i]) end
    S.started = false
    S.stoppedBecause = FAILED_TO_START
    S.lastError = "start: " .. firstLine(err)
    log.e("start failed: %s", tostring(err))
    alertOnce("start|" .. firstLine(err), "Clipboard manager failed to start: " .. firstLine(err) .. "; see its log")
    showStoppedIndicator()
    return false, firstLine(err)
  end
  S.started, S.stoppedBecause = true, nil
  if S.pendingRewrite then
    S.pendingRewrite = nil
    S.saver:touch()
  end
  S.lastError = nil                                      -- a successful start is a fresh state
  S.tickErrors = {}
  log.i("started: %d clips, capture %s", S.history:count(), S.paused and "paused" or "on")
  refreshMenu()
  return true
end

-- Idempotent. Capture goes off first; then the shortcuts, the menu item and the chooser are deleted, and the history
-- flushed, each step on its own so that one failing cleanup skips nothing. The tick stays: it watches the settings.
function M.stop(reason)
  local wasStarted = S.started
  S.started = false
  local function step(label, fn)
    local ok, err = pcall(fn)
    if not ok then log.e("stop: %s failed: %s", label, tostring(err)) end
  end
  step("capture", function() S.capture:cancel() end)
  step("pending paste", function() S.picker:invalidatePaste() end)
  step("shortcuts", function() S.shortcuts:delete() end)
  step("menu", function() S.menu:delete() end)
  step("picker", function() S.picker:destroy() end)
  local result
  step("flush", function() if S.saver then result = S.saver:flush() end end)
  S.stoppedBecause = reason or "stopped by hand"
  if wasStarted then log.i("stopped (%s); history %s", S.stoppedBecause, tostring(result or "not loaded")) end
  showStoppedIndicator()
  return result
end

-- A config.json that cannot be used (a half-saved edit, a typo) changes nothing: the values in force stay, with ⚠.
local function applySettings(new)
  local old = S.settings
  local limit
  if new.fileFailed and old then
    new.values, limit = old.values, S.clipLimit
  else
    limit = Mods.Settings.clipLimit(new)
  end
  S.settings = new
  if limit ~= S.clipLimit then S.clipLimit, S.lowerAt = limit, nil end
  local changed = Mods.Settings.changed(old, new)
  local keys, codes = {}, {}
  for key in pairs(changed) do keys[#keys + 1] = key end
  table.sort(keys)
  local hadProblem = {}
  for _, p in ipairs(old and old.problems or {}) do hadProblem[p.key .. "|" .. p.code] = true end
  for _, p in ipairs(new.problems) do
    codes[#codes + 1] = p.key .. ":" .. p.code
    if not hadProblem[p.key .. "|" .. p.code] then
      if p.code == "same-as-keyboardShortcut" then
        alert("Clipboard manager: pasteKeyboardShortcut uses the same keys as keyboardShortcut: it is unbound")
      elseif new.fileFailed then
        alert("Clipboard manager: " .. P.configPath .. " cannot be used (" .. p.code .. "): "
          .. (old and "the previous settings stay" or "the defaults are used"))
      else
        alert("Clipboard manager: the setting " .. p.key .. " is invalid (" .. p.code .. "); "
          .. (p.key == "maxMemorizedClipsCount" and "no clip is dropped for it" or "its default is used"))
      end
    end
  end
  log.i("settings: changed: %s; problems: %s", #keys > 0 and table.concat(keys, ", ") or "none",
    #codes > 0 and table.concat(codes, ", ") or "none")

  if changed.logLevel or not old then log.setLevel(new.values.logLevel) end
  if not S.started then
    applyClipLimit()
    -- The first load starts; later, a change of the settings retries a failed start, never undoes a stop by hand.
    if not old or S.stoppedBecause == FAILED_TO_START then M.start() end
    return
  end
  applyClipLimit()
  if changed.keyboardShortcut or changed.pasteKeyboardShortcut then S.shortcuts:apply(new.values) end
  if next(changed) then S.picker:invalidatePaste() end
  refreshMenu()
end

-- Reads config.json (it is tiny, and its size and time can miss an edit); applies it only when the content changed.
-- --> true when the settings were (re)applied
local function checkSettings(force)
  local content, _, missing = P.fs.read(P.configPath)
  local key = content and ("content:" .. content) or (missing and "missing" or "unreadable")
  if not force and key == S.settingsKey then return false end
  S.settingsKey = key
  local doc, failure
  if content == nil then
    failure = key
  else
    doc = Mods.Json.decode(content)
    if doc == nil then failure = "invalid-json" end
  end
  applySettings(Mods.Settings.normalize(doc, failure, Mods.Shortcut.parse, Mods.Shortcut.overlaps, Mods.Json.shape))
  return true
end

-- Opens config.json in the default text editor, written with every default first when there is none.
local function editSettings()
  local st, _, missing = P.fs.stat(P.configPath)
  if not st and missing then
    P.fs.ensureDir700(P.dir)
    if not (P.fs.create600(P.configPath) and P.fs.append(P.configPath, Mods.Settings.template())) then
      alert("Clipboard manager: could not create " .. P.configPath)
      return
    end
  end
  P.open({"-t", P.configPath})
end

local function pollCapture()
  if S.started and not S.paused then guarded("capture", function() S.capture:poll() end) end
end

local function tick()
  S.ticks = S.ticks + 1
  if S.ticks % SETTINGS_EVERY_TICKS == 0 then
    guarded("settings check", checkSettings)
    if S.lowerAt then guarded("clip limit", applyClipLimit) end
    if S.started then
      guarded("shortcuts check", function() S.shortcuts:check() end)
      guarded("menu refresh", refreshMenu)
    end
  end
  pollCapture()
end

-- Opens the picker; mode "copy" (the default: the chosen clip goes onto the clipboard) or "paste" (also pasted into
-- the app that was in front). A second press while it is open in the same mode closes it.
function M.show(mode)
  if not S.started then
    alert("Clipboard manager is not running (" .. tostring(S.stoppedBecause) .. ")")
    return false
  end
  return guarded("picker", function() S.picker:show(mode == "paste" and "paste" or "copy") end)
end

-- Puts the clip on the clipboard and moves it to the top; opts {paste = bool, target = hs.application}.
function M.pick(id, opts)
  if not S.started then return false, "not started" end
  local ok, a, b = xpcall(function() return S.picker:pick(id, opts) end, debug.traceback)
  if not ok then
    log.e("pick failed: %s", tostring(a))
    return false, "error"
  end
  return a, b
end

-- Deletes one clip and saves at once. --> "saved" | "missing" | "blocked:<code>" | "failed:<code>"
function M.delete(id)
  if not (S.history and S.history:remove(id)) then return "missing" end
  S.saver:touch()
  local result = S.saver:flush()
  S.picker:historyChanged()
  log.i("clip deleted; history %s", result)
  refreshMenu()
  return result
end

function M.pause()
  if not S.history then return false, "not loaded" end
  if not S.paused then
    S.paused = true
    S.capture:cancel()
    S.saver:touch()
    onSaveResult(S.saver:flush())                        -- at once: a crash must not turn capture on again
    log.i("capture paused")
  end
  refreshMenu()
  return true
end

function M.resume()
  if not S.history then return false, "not loaded" end
  if S.paused then
    S.paused = false
    S.capture:baseline()
    S.saver:touch()
    log.i("capture resumed")
  end
  refreshMenu()
  return true
end

-- Clears the history, saves, removes every other copy in the folder that may hold clips, and says honestly what
-- is left. Asks first unless opts.confirm == false. --> {result, removed, leftovers, message} | {cancelled = true}
function M.clear(opts)
  opts = opts or {}
  if not S.history then return nil, "not loaded" end
  local n = S.history:count()
  if opts.confirm ~= false then
    local yes = P.confirm("Clear the clipboard history?",
      "Delete all " .. n .. " clips from the list and from ~/.clipboard-manager/? Backups (Time Machine) are not touched.",
      "Clear", "Cancel")
    if not yes then return {cancelled = true} end
  end
  S.history:clear()
  S.saver:touch()
  local result = S.saver:flush()
  local purge = Mods.Persistence.purgeCopies(P.dir, P.fs)
  S.picker:historyChanged()                              -- the UI last: it never decides what is erased
  local leftovers = {}
  if result ~= "saved" then leftovers[1] = "history.json" end
  for _, name in ipairs(purge.leftovers) do leftovers[#leftovers + 1] = name end
  if purge.listError then leftovers[#leftovers + 1] = "(the folder could not be listed)" end
  local message
  if result == "saved" and #leftovers == 0 then
    message = "History cleared"
  else
    message = "Cleared from the list, but these may still hold clips: " .. table.concat(leftovers, ", ")
        .. " (in ~/.clipboard-manager/)"
    if result ~= "saved" then message = message .. "; the history file was not updated (" .. result .. ")" end
  end
  log.i("history cleared: %d clips; file %s; %d copies removed; %d left", n, result, #purge.removed, #leftovers)
  alert(message)
  refreshMenu()
  return {result = result, removed = purge.removed, leftovers = leftovers, message = message}
end

-- Re-reads config.json now (the tick does it within 2 s of any change anyway).
function M.reloadSettings()
  return guarded("settings check", checkSettings, true)
end

-- Until the next change of logLevel in the settings.
function M.setLogLevel(level)
  return log.setLevel(level)
end

local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = copy(v) end
  return out
end

function M.statusTable()
  local t = {module = NAME, version = M.VERSION, started = S.started, stoppedBecause = S.stoppedBecause,
             paused = S.paused, lastError = S.lastError, logLevel = log.level(), recentLog = log.recent(),
             logFileProblem = log.fileProblem and log.fileProblem() or nil}
  if P then
    t.hammerspoon = P.hammerspoonVersion()
    t.logFile = P.logPath
    local ok, ax = pcall(P.accessibility)
    t.accessibility = ok and ax or nil
  end
  if S.settings then
    t.settings = {values = copy(S.settings.values), problems = copy(S.settings.problems), file = P and P.configPath}
  end
  if S.shortcuts then t.shortcuts = S.shortcuts:state() end
  if S.history then
    local st = S.saver:state()
    t.history = {count = S.history:count(), max = S.history.max, bytes = S.history:totalBytes(),
                 budget = S.history:budget(), evictedByBudget = S.history:evictedByBudget(), dirty = st.dirty,
                 lastSavedAt = st.lastSavedAt, lastSaveMs = st.lastSaveMs, blocked = st.blocked,
                 lastError = st.lastError, file = P.historyPath}
    if S.loadInfo then
      t.history.droppedAtLoad = S.loadInfo.dropped
      t.history.loadNotice = S.loadInfo.notice
      t.history.loadMs = S.loadInfo.ms
      t.history.quarantinedAs = S.loadInfo.quarantinedAs
    end
  end
  if S.capture then t.capture = S.capture:state() end
  if S.picker then t.picker = S.picker:state() end
  return t
end

function M.statusJson()
  if not P then return "{}" end
  return P.codec.encode(M.statusTable(), true) or "{}"
end

function M.status()
  local t = M.statusTable()
  local lines = {}
  local function add(s) lines[#lines + 1] = s end
  local state = t.started and "running" or ("stopped (" .. tostring(t.stoppedBecause) .. ")")
  add(string.format("%s %s: %s%s", NAME, t.version, state, t.paused and ", capture paused" or ""))
  if t.history then
    local h = t.history
    local s = string.format("history: %d of %d clips, %d of %d bytes", h.count, h.max, h.bytes, h.budget)
    if h.evictedByBudget > 0 then s = s .. string.format(", %d oldest dropped by the size limit", h.evictedByBudget) end
    if h.blocked then s = s .. ", saving blocked (" .. h.blocked .. ")" end
    if h.lastError then s = s .. ", last save failed (" .. h.lastError .. ")" end
    if h.lastSavedAt then s = s .. ", saved " .. os.date("%Y-%m-%d %H:%M:%S", h.lastSavedAt) end
    if h.loadNotice and h.loadNotice ~= "missing" then s = s .. ", at load: " .. h.loadNotice end
    if (h.droppedAtLoad or 0) > 0 then s = s .. string.format(", %d records dropped at load", h.droppedAtLoad) end
    add(s)
  end
  if t.shortcuts then
    local parts = {}
    for _, action in ipairs({"copy", "paste"}) do
      local k = t.shortcuts[action]
      if not k.display then
        parts[#parts + 1] = action .. " none"
      else
        parts[#parts + 1] = string.format("%s %s (%s, %s%s)%s", action, k.display,
          k.kind == "double" and "double tap" or "chord", k.bound and "bound" or "not bound",
          k.bound and (k.active and ", active" or ", not active") or "", k.error and (": " .. k.error) or "")
      end
    end
    add("shortcuts: " .. table.concat(parts, "; "))
    local tap = t.shortcuts.tap
    if tap.running or tap.error then
      add(string.format("key watcher (flagsChanged only): %s, re-enabled %d times, %d double taps%s",
        tap.enabled and "enabled" or "DISABLED", tap.reEnables, tap.doubleTaps, tap.error and (", " .. tap.error) or ""))
    end
    local secure = t.shortcuts.secureInput
    if secure.on ~= nil then
      add("secure input: " .. (secure.on and ("on" .. (secure.holder and (", held by " .. secure.holder) or "")) or "off"))
    end
  end
  if t.capture then
    local c = t.capture
    local skipped = {}
    for _, r in ipairs(Mods.Capture.REASONS) do
      if (c.skipped[r] or 0) > 0 then skipped[#skipped + 1] = r .. " " .. c.skipped[r] end
    end
    add(string.format("capture: %d captured, skipped: %s, unavailable reads: %d", c.captured,
      #skipped > 0 and table.concat(skipped, ", ") or "none", c.unavailableReads))
  end
  if t.settings then
    local codes = {}
    for _, p in ipairs(t.settings.problems) do codes[#codes + 1] = p.key .. ": " .. p.code end
    add("settings: " .. tostring(t.settings.file) .. (#codes > 0 and (", problems: " .. table.concat(codes, "; ")) or ""))
  end
  if t.accessibility ~= nil then add("accessibility (for double taps and pasting): " .. tostring(t.accessibility)) end
  add("log: " .. tostring(t.logFile) .. " (level " .. tostring(t.logLevel) .. ")"
    .. (t.logFileProblem and (": " .. t.logFileProblem) or ""))
  if t.lastError then add("last error: " .. t.lastError) end
  return table.concat(lines, "\n")
end

-- Stops everything this instance started, the tick included (a second load into the same Lua state replaces it).
function M.dispose()
  if S.disposed then return end
  M.stop("disposed")
  S.disposed = true
  if S.saver then S.saver:block("disposed") end          -- no late retry over what a newer instance saved
  if S.tick then
    pcall(function() S.tick:stop() end)
    S.tick = nil
  end
  pcall(function() S.menu:delete() end)
end

local function boot()
  local function sibling(stem) return require(NAME .. "." .. stem) end
  Mods.Platform = sibling("platform")
  Mods.Log = sibling("log")
  Mods.History = sibling("history")
  Mods.Fold = sibling("fold")
  Mods.Policy = sibling("capture_policy")
  Mods.Shortcut = sibling("shortcut")
  Mods.Rows = sibling("rows")
  Mods.Settings = sibling("settings")
  Mods.Persistence = sibling("persistence")
  Mods.Json = sibling("json")
  Mods.Capture = sibling("capture")
  Mods.Hotkey = sibling("hotkey")
  Mods.DoubleTap = sibling("doubletap")
  Mods.Shortcuts = sibling("shortcuts")
  Mods.Picker = sibling("picker")
  Mods.Menu = sibling("menu")
  local foldData = sibling("casefold_data")

  P = Mods.Platform.new({hs = hs, io = io, os = os})
  M._platform = P
  S.fold = Mods.Fold.new(foldData)
  log = Mods.Log.new({level = "info", file = P.logPath, fs = P.fs, sink = hs.logger.new("clipmgr", "info"),
                     now = P.now})
  S.log = log

  S.capture = Mods.Capture.new({
    pasteboard = P.pasteboard, policy = Mods.Policy, isBlank = S.fold.isBlank, log = log, now = P.now,
    history = function() return S.history end, saver = function() return S.saver end,
    frontmost = function() return P.appInfo(P.frontmostApp()) end,
    alert = alert, bytes = Mods.Rows.bytes, onCaptured = refreshMenu, clock = P.clock, after = P.timer.after,
    pollSoon = function() pollCapture() end,
  })
  S.shortcuts = Mods.Shortcuts.new({hs = hs, platform = P, log = log, alert = alert, Shortcut = Mods.Shortcut,
                                    Hotkey = Mods.Hotkey, DoubleTap = Mods.DoubleTap,
                                    onAction = function(action) M.show(action) end})
  S.picker = Mods.Picker.new({
    hs = hs, platform = P, policy = Mods.Policy, rows = Mods.Rows, isBlank = S.fold.isBlank, log = log,
    alert = alert, now = P.now, history = function() return S.history end, saver = function() return S.saver end,
    capture = function() return S.capture end, settings = values, isStarted = function() return S.started end,
    onChanged = refreshMenu, deleteClip = M.delete,
    displays = function()
      return {copy = S.shortcuts:display("copy"), paste = S.shortcuts:display("paste")}
    end,
  })
  S.menu = Mods.Menu.new({
    hs = hs, rows = Mods.Rows, isBlank = S.fold.isBlank, log = log, snapshot = snapshot,
    actions = {
      open = function() M.show("copy") end,
      openPaste = function() M.show("paste") end,
      pick = function(id) M.pick(id, {paste = false}) end,
      pause = M.pause, resume = M.resume,
      clear = function() M.clear() end,
      start = function() M.start() end,
      showStatus = function() print(M.status()); P.openConsole() end,
      reveal = function()
        if P.fs.size(P.historyPath) then P.open({"-R", P.historyPath}) else P.open({P.dir}) end
      end,
      openLog = function() P.open({"-t", P.logPath}) end,
      editSettings = editSettings,
    },
  })

  -- One chained shutdown callback per Lua state: flush, then whatever was there before (never replaced).
  local previous = hs.shutdownCallback
  hs.shutdownCallback = function()
    if not S.disposed then pcall(function() if S.saver then S.saver:flush() end end) end
    if previous ~= nil then pcall(previous) end
  end
  pcall(require, "hs.ipc")

  S.tick = P.timer.every(TICK_SECONDS, function() guarded("tick", tick) end)
  log.i("loaded %s (Hammerspoon %s)", M.VERSION, tostring(P.hammerspoonVersion()))
end

local INSTANCE_KEY = NAME .. "._instance"
local previousInstance = package.loaded[INSTANCE_KEY]
if type(previousInstance) == "table" and type(previousInstance.dispose) == "function" then
  pcall(previousInstance.dispose)
end
package.loaded[INSTANCE_KEY] = M

local ok, err = xpcall(boot, debug.traceback)
if ok then
  ok, err = xpcall(checkSettings, debug.traceback, true)
end
if not ok then
  S.lastError = "load: " .. firstLine(err)
  M.loadError = tostring(err)
  log.e("failed to load: %s", tostring(err))
  alertOnce("load", "Clipboard manager failed to start: " .. firstLine(err) .. "; see its log")
end

return M
