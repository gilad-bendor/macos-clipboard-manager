-- init.lua and the glue (capture, hotkey, picker, menu, platform) against fake_hs.lua.
local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Fake = dofile(T.HERE .. "/fake_hs.lua")

local DIR = Fake.DIR
local HISTORY = DIR .. "/history.json"
local CONFIG = DIR .. "/config.json"
local NAME = Fake.NAME
local MARKER = "SYNTHETIC-CLIP-MARKER-9d1e"
local TEXT = Fake.TEXT
local CONCEALED = "org.nspasteboard.ConcealedType"
-- A chord for the copy shortcut (the defaults are double taps): the hotkey tests use it.
local CHORD = {keyboardShortcut = "alt+v"}
local LALT, RALT, LCMD, LSHIFT = Fake.KEYS.lalt, Fake.KEYS.ralt, Fake.KEYS.lcmd, Fake.KEYS.lshift

-- test(name, fn(boot)): boot(values, opts) installs a fresh fake, writes config.json and loads the module.
local function test(name, fn)
  T.test(name, function()
    local envs = {}
    local function boot(values, opts)
      opts = opts or {}
      local env = Fake.new(T):install()
      envs[#envs + 1] = env
      if opts.userShutdown then env:userShutdown() end
      if values ~= false then env:config(values or {}) end
      if opts.history then env:mkdirs(DIR); env:put(HISTORY, opts.history) end
      if opts.before then opts.before(env) end
      local M = env:load()
      return env, M
    end
    local ok, err = xpcall(fn, debug.traceback, boot)
    for _, env in ipairs(envs) do env:uninstall() end
    if not ok then error(err, 0) end
  end)
end

local function S(env) return env.M._state end
local function texts(env)
  local out = {}
  for i, c in ipairs(S(env).history:list()) do out[i] = c.text end
  return out
end
local function lastAlert(env) return env.alerts[#env.alerts] end
local function copyAndTick(env, text, types, app)
  env:copy(text, types, app)
  env:advance(1)
end
local function historyFile(env, records, extra)
  local doc = extra or {schema = 1, paused = false, clips = records}
  return T.json.encode(doc)
end

-- Start and stop ----------------------------------------------------------------------------------------------------

test("loads, starts, one flagsChanged-only tap for the two double taps, 📋, one tick, chained shutdown",
  function(boot)
  local env, M = boot({}, {userShutdown = true})
  T.ok(M.statusTable().started)
  T.eq(#env:liveMenubars(), 1)
  T.eq(env:liveMenubars()[1].title, "📋")
  T.eq(env:liveMenubars()[1].autosaveName, NAME)
  T.eq(env:liveHotkeys(), 0, "no chord")
  T.eq(#env:liveTaps(), 1)
  T.eq(env:liveTaps()[1].types, {12}, "flagsChanged only, never keyDown or keyUp")
  local sc = M.statusTable().shortcuts
  T.eq({sc.copy.canonical, sc.copy.display, sc.copy.kind, sc.copy.active}, {"lalt lalt", "left ⌥⌥", "double", true})
  T.eq({sc.paste.canonical, sc.paste.display}, {"ralt ralt", "right ⌥⌥"})
  T.eq(env:runningTimers(true), 1, "one tick")
  T.ok(env.ipcLoaded)
  T.eq(M.statusTable().version, M.VERSION)
  T.eq(#env.alerts, 0)
  env.hs.shutdownCallback()
  T.eq(env.shutdownCalls, {"user"}, "the previous callback still runs")
end)

test("no settings file: runs with the defaults, silently, and creates no config.json", function(boot)
  local env, M = boot(false)
  T.ok(M.statusTable().started)
  T.eq(env:liveMenubars()[1].title, "📋")
  T.eq(M.statusTable().shortcuts.copy.display, "left ⌥⌥")
  T.eq(#env.alerts, 0)
  T.eq(env:get(CONFIG), nil)
  copyAndTick(env, "first run")
  env:advance(2)
  T.eq(env:history().savedBy, M.VERSION)
  T.eq(env.dirs[DIR].perms, "rwx------")
end)

test("loading never raises when a sibling throws; status says why; the user's init.lua goes on", function(boot)
  local env, M = boot({}, {before = function()
    package.preload[NAME .. ".capture"] = function() error("boom in capture") end
  end})
  package.preload[NAME .. ".capture"] = nil
  T.ok(type(M) == "table")
  T.contains(M.status(), "boom in capture")
  T.contains(M.statusTable().lastError, "load: ")
  T.eq(#env.alerts, 1)
  T.contains(env.alerts[1], "failed to start")
  T.eq(env:liveHotkeys(), 0)
end)

test("a failing start undoes what it acquired, in reverse", function(boot)
  local env, M = boot({keyboardShortcut = "alt+v"}, {before = function(e) e.failMenubar = true end})
  T.no(M.statusTable().started)
  T.eq(M.statusTable().stoppedBecause, "failed to start")
  T.eq(env:liveHotkeys(), 0, "the hotkey was deleted")
  T.eq(#env:liveTaps(), 0, "the tap was stopped")
  T.contains(lastAlert(env), "failed to start")
  env.failMenubar = false
  T.ok(M.start())
  T.eq(env:liveHotkeys(), 1)
  T.eq(#env:liveTaps(), 1)
  T.eq(M.statusTable().lastError, nil)
end)

test("a menu item that fails to be configured is deleted; no rewrite timer outlives the failed start", function(boot)
  local records = {{text = "kept"}, {text = "kept"}}   -- a duplicate: the load wants a rewrite
  local env, M = boot({}, {history = historyFile(nil, records), before = function(e)
    local native = e.hs.menubar.new
    e.hs.menubar.new = function(...)
      local item = native(...)
      if e.failSetMenu then item.setMenu = function() error("synthetic setMenu failure") end end
      return item
    end
    e.failSetMenu = true
  end})
  T.no(M.statusTable().started)
  T.eq(#env:liveMenubars(), 0, "no item, not even the stopped indicator")
  T.eq(env:liveHotkeys(), 0)
  T.eq(env:runningTimers(false), 0, "no one-shot timer (no save deadline)")
  T.eq(env:runningTimers(true), 1, "only the tick")
  local before = env:get(HISTORY)
  env:advance(5)
  T.eq(env:get(HISTORY), before, "nothing written while stopped")
  env.failSetMenu = false
  T.ok(M.start())
  env:advance(2)
  T.eq(#env:history().clips, 1, "the rewrite is saved once started")
end)

test("start twice binds once", function(boot)
  local env, M = boot()
  local created = env.hotkeysCreated
  T.ok(M.start())
  T.eq(env.hotkeysCreated, created)
  T.eq(#env:liveMenubars(), 1)
end)

test("stop: capture off first; hotkey, menu and chooser deleted; history flushed", function(boot)
  local env, M = boot()
  M.show()
  copyAndTick(env, "pending")
  local sawStarted
  local picker = S(env).picker
  local realInvalidate = picker.invalidatePaste
  picker.invalidatePaste = function(self) sawStarted = S(env).started; return realInvalidate(self) end
  T.eq(M.stop(), "saved")
  T.eq(sawStarted, false, "capture was off before the first cleanup step")
  T.eq(env:liveHotkeys(), 0)
  T.eq(env.choosers[1].deleted, true)
  T.eq(env:history().clips[1].text, "pending")
  T.eq(M.stop(), "clean", "idempotent")
  copyAndTick(env, "after stop")
  T.eq(texts(env), {"pending"})
end)

test("stop: a throwing step skips nothing", function(boot)
  local env, M = boot()
  M.show()
  copyAndTick(env, "x")
  S(env).shortcuts.delete = function() error("shortcuts delete exploded") end
  T.eq(M.stop(), "saved")
  T.eq(#env:liveMenubars(), 1, "only the ⚠ stopped indicator (stopped by hand)")
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.ok(env.choosers[1].deleted)
end)

test("one tick and one chained shutdown callback per Lua state, across stop/start cycles", function(boot)
  local env, M = boot({}, {userShutdown = true})
  for _ = 1, 3 do M.stop(); M.start() end
  T.eq(env:runningTimers(true), 1)
  copyAndTick(env, "flushed at shutdown")
  env.hs.shutdownCallback()
  T.eq(env:history().clips[1].text, "flushed at shutdown")
  T.eq(env.shutdownCalls, {"user"})
end)

-- A reload's teardown runs the shutdown callbacks, and Hammerspoon's hs.ipc forwards every print, the console logger's
-- lines included, to each connected `hs` CLI: a send to one that is exiting can crash Hammerspoon.
test("the shutdown callback says nothing to the console, whether its flush saves, fails or is blocked", function(boot)
  for _, case in ipairs({"saves", "write fails", "blocked"}) do
    local env = boot({}, {userShutdown = true})
    copyAndTick(env, "a clip: " .. case)
    if case == "write fails" then env.fail.writeJson = true end
    if case == "blocked" then S(env).saver:block("test") end
    local printed, logged = #env.printed, #env.consoleLines
    env.hs.shutdownCallback()
    T.eq(#env.printed - printed, 0, case .. ": printed " .. table.concat(env.printed, " | "))
    T.eq(#env.consoleLines - logged, 0, case .. ": logged " .. table.concat(env.consoleLines, " | "))
    T.eq(env.shutdownCalls, {"user"}, case .. ": the previous callback still runs")
    if case == "saves" then T.eq(env:history().clips[1].text, "a clip: saves") end
  end
end)

test("a second load into the same Lua state disposes the first instance", function(boot)
  local env, M = boot()
  package.loaded[NAME] = nil
  local M2 = require(NAME)
  T.ok(M2 ~= M)
  T.eq(env:runningTimers(true), 1)
  T.eq(#env:liveTaps(), 1)
  T.eq(#env:liveMenubars(), 1)
end)

-- Settings ---------------------------------------------------------------------------------------------------------

test("a changed config.json is applied within 4 ticks; even one of the same size and time; an unchanged one is not applied again", function(boot)
  local env, M = boot()
  env:config({maxMenuClipsCount = 5})
  env:advance(2)
  T.eq(M.statusTable().settings.values.maxMenuClipsCount, 5)
  local applied = S(env).settings
  env:advance(4)
  T.ok(S(env).settings == applied, "not applied again")
  -- same inode, size and mtime
  local f = env.files[CONFIG]
  f.content = f.content:gsub('"maxMenuClipsCount": 5', '"maxMenuClipsCount": 7')
  env:advance(2)
  T.eq(M.statusTable().settings.values.maxMenuClipsCount, 7)
end)

test("a config.json that cannot be used keeps the settings in force, with ⚠; a fixed one applies", function(boot)
  local env, M = boot({maxMenuClipsCount = 5})
  env:put(CONFIG, '{"maxMenuClipsCount": 7,')
  env:advance(2)
  local st = M.statusTable()
  T.ok(st.started)
  T.eq(st.settings.values.maxMenuClipsCount, 5)
  T.eq(st.settings.problems, {{key = "config.json", code = "invalid-json"}})
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.contains(lastAlert(env), "config.json cannot be used (invalid-json): the previous settings stay")
  env:config({maxMenuClipsCount = 7})
  env:advance(2)
  T.eq(M.statusTable().settings.values.maxMenuClipsCount, 7)
  T.eq(env:liveMenubars()[1].title, "📋")
end)

test("a config.json that cannot be used at the first load: the defaults, with ⚠", function(boot)
  local env, M = boot(false, {before = function(e)
    e:mkdirs(DIR)
    e:put(CONFIG, "[null]")
  end})
  T.ok(M.statusTable().started)
  T.eq(M.statusTable().settings.values.maxMenuClipsCount, 20)
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.contains(lastAlert(env), "config.json cannot be used (not-an-object): the defaults are used")
end)

test("a removed config.json means the defaults again", function(boot)
  local env, M = boot({maxMenuClipsCount = 5})
  env.files[CONFIG] = nil
  env:advance(2)
  T.eq(M.statusTable().settings.values.maxMenuClipsCount, 20)
  T.eq(#env.alerts, 0)
end)

test("a stop by hand survives a settings change; start reuses the history in memory, trimmed to the new max",
  function(boot)
  local env, M = boot()
  for i = 1, 6 do copyAndTick(env, "clip " .. i) end
  M.stop()
  env:put(HISTORY, historyFile(env, {{text = "a stale disk copy"}}))
  env:config({maxMemorizedClipsCount = 3})
  env:advance(34)
  T.no(M.statusTable().started)
  T.ok(M.start())
  T.eq(texts(env), {"clip 6", "clip 5", "clip 4"})
  env:advance(2)
  T.eq(#env:history().clips, 3, "the trimmed history is saved")
end)

test("a settings change retries a failed start", function(boot)
  local env, M = boot(nil, {before = function(e) e.failMenubar = true end})
  T.no(M.statusTable().started)
  env.failMenubar = false
  env:config({maxMenuClipsCount = 5})
  env:advance(2)
  T.ok(M.statusTable().started)
end)

test("Edit settings: writes the defaults, 0600, when there is no file; never touches an existing one", function(boot)
  local env, M = boot(false)
  env:clickMenu("Edit settings")
  T.eq(env.opened[1].args, {"-t", CONFIG})
  T.eq(env.files[CONFIG].perms, "rw-------")
  T.eq(T.json.decode(env:get(CONFIG)).maxMemorizedClipsCount, 200)
  env:advance(2)
  T.eq(M.statusTable().settings.problems, {})
  env:put(CONFIG, '{"maxMenuClipsCount": 7}')
  env:clickMenu("Edit settings")
  T.eq(env:get(CONFIG), '{"maxMenuClipsCount": 7}')
end)

test("an invalid value: its default, ⚠ in the menu, one alert, a problem code; no raw value echoed", function(boot)
  local env, M = boot({keyboardShortcut = MARKER})
  local st = M.statusTable()
  T.eq(st.settings.problems, {{key = "keyboardShortcut", code = "not-a-shortcut"}})
  T.eq(st.shortcuts.copy.display, "left ⌥⌥")
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.eq(#env.alerts, 1)
  T.no(env:allOutput():find(MARKER, 1, true))
  T.no(M.statusJson():find(MARKER, 1, true))
end)

test("a lowered maxMemorizedClipsCount trims and saves once it has stood for 30 s", function(boot)
  local env, M = boot()
  for i = 1, 5 do copyAndTick(env, "c" .. i) end
  env:config({maxMemorizedClipsCount = 2})
  env:advance(28)
  T.eq(#texts(env), 5, "not yet")
  env:advance(6)
  T.eq(texts(env), {"c5", "c4"})
  env:advance(2)
  T.eq(#env:history().clips, 2)
end)

local function clips(n)
  local records = {}
  for i = 1, n do records[i] = {text = "clip " .. i, addedAt = 1794000000, touchedAt = 1794000000} end
  return T.json.encode({schema = 1, paused = false, clips = records})
end

test("a settings file or a maximum that cannot be used at the first load drops no clip; fixing it applies", function(boot)
  for label, content in pairs({["invalid JSON"] = '{"maxMemorizedClipsCount": 1000,,}', ["not an object"] = "[]",
                               ["out of range"] = '{"maxMemorizedClipsCount": 1500}'}) do
    local env, M = boot(false, {history = clips(300), before = function(e) e:put(CONFIG, content) end})
    env:advance(40)
    T.eq(#env:history().clips, 300, label)
    T.eq(#texts(env), 300, label)
    env:config({maxMemorizedClipsCount = 250})
    env:advance(40)
    T.eq(#env:history().clips, 250, label .. ", then fixed")
  end
  local env = boot({maxMemorizedClipsCount = 1000}, {history = clips(300),
                                                     before = function(e) e.fail.read[CONFIG] = true end})
  env:advance(40)
  T.eq(#env:history().clips, 300, "unreadable")
end)

test("while running, a passing or an unusable maximum drops no clip", function(boot)
  local env, M = boot({maxMemorizedClipsCount = 1000}, {history = clips(300)})
  for label, content in pairs({["half-typed"] = '{"maxMemorizedClipsCount": 5}', ["missing"] = false}) do
    if content then env:put(CONFIG, content) else env.files[CONFIG] = nil end
    env:advance(20)
    env:config({maxMemorizedClipsCount = 1000})
    env:advance(40)
    T.eq(#texts(env), 300, label)
  end
  for label, content in pairs({["out of range"] = '{"maxMemorizedClipsCount": 1500}', ["invalid JSON"] = '{"maxMem'}) do
    env:put(CONFIG, content)
    env:advance(40)
    T.eq(#texts(env), 300, label)
  end
  T.eq(#env:history().clips, 300)
end)

test("a lower maximum that is then broken drops nothing", function(boot)
  local env = boot({maxMemorizedClipsCount = 1000}, {history = clips(300)})
  env:config({maxMemorizedClipsCount = 5})
  env:advance(4)
  env:put(CONFIG, '{"maxMem')
  env:advance(60)
  T.eq(#env:history().clips, 300)
end)

test("a disposed instance never saves again", function(boot)
  local env, M = boot()
  copyAndTick(env, "a")
  env.fail.writeJson = true
  M.dispose()
  env.fail.writeJson = false
  env:put(HISTORY, clips(3))
  env:advance(120)
  T.eq(#env:history().clips, 3)
end)

test("an existing data folder is made private", function(boot)
  local env = boot({}, {before = function(e) e:mkdirs(DIR); e.dirs[DIR].perms = "rwxr-xr-x" end})
  T.eq(env.dirs[DIR].perms, "rwx------")
end)

-- Hotkey -----------------------------------------------------------------------------------------------------------

test("hotkey: the same canonical form or an alias is no rebind", function(boot)
  local env, M = boot(CHORD)
  local created = env.hotkeysCreated
  S(env).shortcuts.hotkeys.copy:apply("option+v")
  S(env).shortcuts.hotkeys.copy:apply("Alt + V")
  T.eq(env.hotkeysCreated, created)
end)

test("hotkey: a rebind binds the new one, then deletes the old", function(boot)
  local env, M = boot(CHORD)
  env:config({keyboardShortcut = "ctrl+alt+v"})
  env:advance(2)
  T.eq(env:liveHotkeys(), 1)
  T.eq(env.hs.hotkey.getHotkeys()[1].idx, "⌃⌥V")
  T.eq(M.statusTable().shortcuts.copy.display, "⌃⌥V")
  env:press("⌃⌥V")
  T.ok(env:chooser().visible)
end)

test("hotkey: another module's key is refused, the candidate deleted, the old binding kept", function(boot)
  local env, M = boot(CHORD)
  local other = env.hs.hotkey.new({"ctrl", "alt", "cmd"}, "p", function() end)
  other:enable()
  env:config({keyboardShortcut = "ctrl+alt+cmd+p"})
  env:advance(2)
  local hk = M.statusTable().shortcuts.copy
  T.contains(hk.error, "⌃⌥⌘P is already a Hammerspoon hotkey of another module")
  T.eq(hk.display, "⌥V")
  T.ok(hk.bound)
  T.eq(env:liveHotkeys(), 2, "ours and the other module's")
  T.ok(other.enabled, "the other module's hotkey is untouched")
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.contains(lastAlert(env), "another module")
  env:config({keyboardShortcut = "alt+v", logLevel = "debug"})
  env:advance(2)
  T.eq(M.statusTable().shortcuts.copy.error, nil, "back to the bound shortcut clears the error")
end)

test("hotkey: failed rebinds leave no objects behind (hs.hotkey.assignable would leave one)", function(boot)
  local env, M = boot(CHORD)
  env.failEnable["⌃⌥V"] = true
  env:config({keyboardShortcut = "ctrl+alt+v"})
  env:advance(2)
  T.eq(env:liveHotkeys(), 1)
  T.contains(M.statusTable().shortcuts.copy.error, "could not be registered")
  env.badKeys["f13"] = true
  env:config({keyboardShortcut = "alt+f13"})
  env:advance(2)
  T.eq(env:liveHotkeys(), 1)
  T.contains(M.statusTable().shortcuts.copy.error, "could not be created")
  T.eq(env.hs.hotkey.getHotkeys()[1].idx, "⌥V")
end)

test("hotkey: shadowed by a module loaded later -> active false, ⚠", function(boot)
  local env, M = boot(CHORD)
  T.ok(M.statusTable().shortcuts.copy.active)
  env.hs.hotkey.new({"alt"}, "v", function() end):enable()
  T.no(M.statusTable().shortcuts.copy.active)
  env:advance(2)
  T.eq(env:liveMenubars()[1].title, "📋⚠")
end)

-- Double taps -------------------------------------------------------------------------------------------------------

test("double tap: left ⌥⌥ opens the copy picker, right ⌥⌥ the paste picker, asynchronously", function(boot)
  local env, M = boot()
  copyAndTick(env, "one")
  env:modifier(LALT, true); env:advance(0.1); env:modifier(LALT, false); env:advance(0.15)
  env:modifier(LALT, true); env:advance(0.1); env:modifier(LALT, false)
  T.eq(#env.choosers, 0, "never inside the tap's callback")
  env:advance(0)
  T.ok(env:chooser().visible)
  T.eq(M.statusTable().picker.mode, "copy")
  env:choose(1)
  env:advance(2)
  T.eq(#env.keyStrokes, 0, "copy only")
  env:doubleTap(RALT)
  T.ok(env:chooser().visible)
  T.eq(M.statusTable().picker.mode, "paste")
  T.eq(M.statusTable().shortcuts.tap.doubleTaps, 2)
end)

test("double tap: a slow press, a long gap, another modifier, mixed sides or a held second press never fire",
  function(boot)
  local env = boot()
  local function opened() return #env.choosers > 0 and env:chooser().visible end
  env:doubleTap(LALT, 0.31)
  T.no(opened(), "a press held over 0.30 s")
  env:advance(1)
  env:doubleTap(LALT, 0.1, 0.41)
  T.no(opened(), "a gap over 0.40 s")
  env:advance(1)
  env:doubleTap(LALT, 0.1, 0.15, 0.6)
  T.no(opened(), "the second press held (⌥⌥-hold)")
  env:advance(1)
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0.1)
  env:modifier(RALT, true); env:advance(0.05); env:modifier(RALT, false); env:advance(0)
  T.no(opened(), "left then right")
  env:advance(1)
  env:modifier(LALT, true); env:advance(0.05)
  env:modifier(LSHIFT, true, {alt = true, shift = true}); env:modifier(LSHIFT, false, {alt = true}); env:advance(0.05)
  env:modifier(LALT, false); env:advance(0.1)
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0)
  T.no(opened(), "another modifier during the first tap")
  env:advance(1)
  env:doubleTap(LCMD)
  T.no(opened(), "an unbound key (left ⌘)")
  env:advance(1)
  env:doubleTap(LALT)
  T.ok(opened(), "then a clean double tap works")
end)

test("double tap: 'alt alt' means either key, the same one twice; a chord and a double tap can be mixed", function(boot)
  local env, M = boot({keyboardShortcut = "alt alt", pasteKeyboardShortcut = "ctrl+alt+v"})
  T.eq(env:liveHotkeys(), 1)
  env:doubleTap(RALT)
  T.ok(env:chooser().visible)
  T.eq(M.statusTable().picker.mode, "copy")
  env:press("⌃⌥V")
  T.eq(M.statusTable().picker.mode, "paste", "the chord switches it to paste")
end)

test("no double tap configured: no event tap at all; configuring one creates it", function(boot)
  local env, M = boot({keyboardShortcut = "ctrl+alt+v", pasteKeyboardShortcut = "ctrl+cmd+v"})
  T.eq(#env.taps, 0)
  T.eq(env:liveHotkeys(), 2)
  env:config({keyboardShortcut = "ctrl+alt+v", pasteKeyboardShortcut = "rcmd rcmd"})
  env:advance(2)
  T.eq(#env:liveTaps(), 1)
  T.eq(env:liveHotkeys(), 1)
  M.stop()
  T.eq(#env:liveTaps(), 0, "stopped with the module")
  T.eq(env:liveHotkeys(), 0)
end)

test("the watchdog re-enables a tap macOS disabled, and counts it", function(boot)
  local env, M = boot()
  local tap = env:liveTaps()[1]
  tap.enabled = false
  T.no(M.statusTable().shortcuts.copy.active)
  env:advance(2)
  T.ok(tap.enabled)
  T.eq(M.statusTable().shortcuts.tap.reEnables, 1)
  T.contains(M.status(), "re-enabled 1 times")
  env:doubleTap(LALT)
  T.ok(env:chooser().visible)
end)

test("double taps without Accessibility, or a tap that cannot start: ⚠ naming it; the menu still works", function(boot)
  local env, M = boot()
  env.accessibility = false
  env:advance(2)
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.ok(env:menuItem("⚠ double taps need Accessibility for Hammerspoon"))
  T.ok(env:menuItem("Open clipboard history (copy)   left ⌥⌥ ⚠"))
  local env2, M2 = boot(nil, {before = function(e) e.failTap = true end})
  T.ok(M2.statusTable().started, "the module runs")
  T.ok(env2:menuItem("⚠ double taps: the key watcher is not running"))
  env2:clickMenu("Open clipboard history (copy)")
  T.ok(env2:chooser().visible)
  env2.failTap = false
  env2:advance(10)
  T.eq(#env2:liveTaps(), 1, "retried by the watchdog, at most every 10 s")
end)

test("the two shortcuts overlap: the first is bound, the second unbound with ⚠", function(boot)
  local env, M = boot({keyboardShortcut = "alt alt", pasteKeyboardShortcut = "lalt lalt"})
  local st = M.statusTable()
  T.eq(st.settings.problems, {{key = "pasteKeyboardShortcut", code = "same-as-keyboardShortcut"}})
  T.eq(st.shortcuts.paste.bound, false)
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  env:doubleTap(LALT)
  T.eq(M.statusTable().picker.mode, "copy")
  local env2, M2 = boot({keyboardShortcut = "ralt ralt"})
  T.eq(M2.statusTable().settings.problems, {{key = "pasteKeyboardShortcut", code = "same-as-keyboardShortcut"}},
    "the paste default overlaps a copy shortcut set to it")
end)

test("secure input: an ⌥-only chord gets ⚠ naming the holder; ⌃⌥ chords and double taps do not", function(boot)
  local env, M = boot({keyboardShortcut = "alt+v", pasteKeyboardShortcut = "alt+shift+v"},
    {before = function(e)
      e.secureInput = true
      e.taskOutput["/bin/sh"] = "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow\n"
    end})
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while loginwindow holds secure input"))
  T.ok(env:menuItem("⚠ paste shortcut ⌥⇧V is withheld by macOS while loginwindow holds secure input"))
  T.no(M.statusTable().shortcuts.copy.active)
  T.contains(M.status(), "secure input: on, held by loginwindow")
  local tasks = #env.opened
  env:advance(10)
  T.eq(#env.opened, tasks, "the holder is looked up at most once a minute")
  env.secureInput = false
  env:advance(2)
  T.no(env:menuItem("⚠ copy shortcut"))
  local env2, M2 = boot({keyboardShortcut = "ctrl+alt+v"}, {before = function(e) e.secureInput = true end})
  T.no(env2:menuItem("⚠ copy shortcut"))
  T.eq(#env2.opened, 0, "nothing to look up")
  T.eq(M2.statusTable().shortcuts.secureInput.on, nil)
end)

-- Swaps, tap failures, mode switches, the log, secure input ----------------------------------------------------------

test("a live swap of two chords: each key opens its new action; converging on one chord binds copy", function(boot)
  local env, M = boot({keyboardShortcut = "ctrl+alt+v", pasteKeyboardShortcut = "ctrl+cmd+v"})
  env:config({keyboardShortcut = "ctrl+cmd+v", pasteKeyboardShortcut = "ctrl+alt+v"})
  env:advance(2)
  local sc = M.statusTable().shortcuts
  T.eq({sc.copy.display, sc.copy.bound, sc.copy.error, sc.paste.display, sc.paste.bound, sc.paste.error},
    {"⌃⌘V", true, nil, "⌃⌥V", true, nil})
  T.eq(env:liveHotkeys(), 2)
  env:press("⌘⌃V")  -- hs.hotkey's idx order: ⌘⌃⌥⇧
  T.eq(M.statusTable().picker.mode, "copy")
  env:press("⌃⌥V")
  T.eq(M.statusTable().picker.mode, "paste")
  env:config({keyboardShortcut = "ctrl+alt+v", pasteKeyboardShortcut = "ctrl+alt+v"})
  env:advance(2)
  sc = M.statusTable().shortcuts
  T.eq({sc.copy.display, sc.copy.bound, sc.copy.error, sc.paste.bound}, {"⌃⌥V", true, nil, false})
  T.eq(env:liveHotkeys(), 1)
  M.show("copy"); M.show("copy")
  env:press("⌃⌥V")
  T.eq(M.statusTable().picker.mode, "copy", "the shared chord opens copy, never paste")
  T.contains(table.concat(env.alerts, "\n"), "pasteKeyboardShortcut uses the same keys as keyboardShortcut: it is unbound")
end)

test("a tap macOS refuses (start returns it, but disabled): ⚠, never counted as re-enabled, no starts untrusted",
  function(boot)
  local env, M = boot(nil, {before = function(e) e.tapStartFails = true end})
  T.ok(M.statusTable().started)
  T.eq(env:liveMenubars()[1].title, "📋⚠")
  T.ok(env:menuItem("⚠ double taps: the key watcher is not running (macOS did not start it)"))
  T.eq(M.statusTable().shortcuts.copy.bound, false)
  env:advance(30)
  T.eq(M.statusTable().shortcuts.tap.reEnables, 0)
  local tap = env.taps[1]
  env.accessibility = false
  local starts = tap.starts
  env:advance(30)
  T.eq(tap.starts, starts, "no start while Hammerspoon is untrusted")
  env.accessibility = true
  env.tapStartFails = false
  env:advance(10)
  T.ok(tap.enabled)
  T.eq(M.statusTable().shortcuts.tap.reEnables, 0, "a first start is no recovery")
  T.eq(env:liveMenubars()[1].title, "📋")
  tap.enabled = false
  env.tapStartFails = true
  env:advance(2)
  T.eq(M.statusTable().shortcuts.tap.reEnables, 0, "a restart that did not take is not counted")
  T.ok(env:menuItem("⚠ double taps: the key watcher is not running"))
  env.tapStartFails = false
  env:advance(10)
  T.eq(M.statusTable().shortcuts.tap.reEnables, 1, "a restart that took")
end)

test("a half gesture or a queued fire never crosses a rebind or a tap interruption", function(boot)
  local env, M = boot()
  local t0 = env.time                                  -- the settings check runs every 2 s from here
  local function opened() return #env.choosers > 0 and env:chooser().visible end
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0.05)
  env:config({keyboardShortcut = "rcmd rcmd", pasteKeyboardShortcut = "lalt lalt"})
  M.reloadSettings()
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0)
  T.no(opened(), "the first half was under the old binding")
  env:advance(1)
  env:doubleTap(LALT)
  T.eq(M.statusTable().picker.mode, "paste", "a whole gesture under the new binding")
  M.show("paste")
  env:advance(1)
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0.05)
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false)
  env:config({keyboardShortcut = "ctrl+alt+v", pasteKeyboardShortcut = "ctrl+cmd+v"})
  M.reloadSettings()
  env:advance(0)
  T.no(opened(), "the queued fire died with its binding")
  T.eq(#env:liveTaps(), 0)
  env:config({})
  env:advance(2)
  env:advance(2 - ((env.time - t0) % 2) - 0.15)       -- 0.15 s before the next check
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false)
  env:liveTaps()[1].enabled = false                    -- macOS disables it mid-gesture
  env:advance(0.15)
  T.ok(env:liveTaps()[1].enabled, "re-enabled at the check, 0.15 s later")
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0)
  T.no(opened(), "no gesture across the interruption")
end)

test("switching a filtered picker to paste shows it on every row and in a note; query and selection kept", function(boot)
  local env, M = boot()
  env.front = env:app("Code", "com.microsoft.VSCode", 4242)
  copyAndTick(env, "needle one"); copyAndTick(env, "other"); copyAndTick(env, "needle two")
  M.show("copy")
  env:type("needle")
  env:chooser():selectedRow(2)
  T.no(env:chooser()._choices[1].subText:find("pastes", 1, true))
  M.show("paste")
  T.eq(env:chooser():query(), "needle")
  T.eq(env:shownTexts(), {"needle two", "needle one"})
  for _, choice in ipairs(env:chooser()._choices) do
    T.eq(choice.subText:sub(1, #"⏎ pastes into Code · "), "⏎ pastes into Code · ")
  end
  T.eq(env:chooser():selectedRow(), 2)
  T.eq(lastAlert(env), "Enter now pastes into Code")
  env:type("needle o")
  T.contains(env:chooser()._choices[1].subText, "⏎ pastes into Code · ")
  M.show("copy")
  T.eq(lastAlert(env), "Enter now copies only")
  T.no(env:chooser()._choices[1].subText:find("pastes", 1, true))
end)

test("the log: a chmod or precreate failure writes nothing to a wider file; ⚠, console only", function(boot)
  local env, M = boot(nil, {before = function(e) e:config({}); e.fail.chmod = true end})
  local f = env.files[DIR .. "/clipboard-manager.log"]
  T.ok(not f or f.content == "", "no line in a file that is not private")
  T.ok(env:menuItem("⚠ the log file could not be made private (0600): logging to the console only"))
  T.contains(M.status(), "logging to the console only")
  T.ok(#env.consoleLines > 0, "the console still gets the lines")
  local env2 = boot(nil, {before = function(e) e:config({}); e.fail.create = true end})
  T.eq(env2.files[DIR .. "/clipboard-manager.log"], nil)
  T.ok(env2:menuItem("⚠ the log file could not be made private"))
  env2.fail.create = false
  env2:advance(60)
  M.setLogLevel("info")
  copyAndTick(env2, "x")
  env2.M.reloadSettings()
  T.eq(env2.files[DIR .. "/clipboard-manager.log"].perms, "rw-------", "retried a minute later")
end)

test("the log rotates at its threshold with both files 0600", function(boot)
  local env = boot(nil, {before = function(e)
    e:config({})
    e:put(DIR .. "/clipboard-manager.log", string.rep("x", 512 * 1024 - 10), "rw-------")
  end})
  env.M.reloadSettings()
  local log, old = env.files[DIR .. "/clipboard-manager.log"], env.files[DIR .. "/clipboard-manager.log.1"]
  T.ok(old and #old.content >= 512 * 1024 - 10, "rotated")
  T.eq({log.perms, old.perms}, {"rw-------", "rw-------"})
  T.ok(#log.content > 0 and #log.content < 4096)
end)

for _, how in ipairs({"nil", "false"}) do
  test("the secure-input holder lookup failing (task " .. how .. ") never stops start, capture or the picker",
    function(boot)
    local env, M = boot({keyboardShortcut = "alt+v"}, {before = function(e)
      e.secureInput = true
      e.taskNew = how
    end})
    T.ok(M.statusTable().started)
    T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while an unknown process holds secure input"))
    copyAndTick(env, "captured")
    T.eq(texts(env), {"captured"})
    M.show("copy")
    T.ok(env:chooser().visible)
  end)
end

test("the secure-input holder: renewed after an off period, 'a process' while pending, a stale result ignored",
  function(boot)
  local env, M = boot({keyboardShortcut = "alt+v"}, {before = function(e)
    e.secureInput = true
    e.taskAsync = true
    e.taskOutput["/bin/sh"] = "/x/OldHolder\n"
  end})
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while a process holds secure input"))
  env:finishTasks()
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while OldHolder holds"))
  env.secureInput = false
  env:advance(2)
  env.secureInput = true
  env.taskOutput["/bin/sh"] = "/x/NewHolder\n"
  env:advance(2)
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while a process holds"), "not the old name")
  env:finishTasks()
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while NewHolder holds"))
  env.taskOutput["/bin/sh"] = "/x/Stale\n"
  env.secureInput = false
  env:advance(2)
  env.secureInput = true
  env:advance(2)
  local lookups = #env.pendingTasks
  T.eq(lookups, 1, "one lookup in flight")
  env.secureInput = false
  env:advance(2)
  env:finishTasks()
  env.secureInput = true
  env.taskOutput["/bin/sh"] = "/x/Current\n"
  env:advance(2)
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while a process holds"), "the stale result was ignored")
end)


test("a mode switch relabels the rows shown without searching again: Enter acts on the same clip", function(boot)
  local env, M = boot()
  env.front = env:app("Code", "com.microsoft.VSCode", 4242)
  copyAndTick(env, "needle one"); copyAndTick(env, "needle two")
  M.show("copy")
  env:type("needle")
  T.eq(env:shownTexts(), {"needle two", "needle one"})
  env:chooser():selectedRow(1)
  copyAndTick(env, "needle three")                     -- a new matching clip arrives while the picker is open
  M.show("paste")
  T.eq(env:shownTexts(), {"needle two", "needle one"}, "the same rows")
  env:choose(env:chooser():selectedRow())
  env:advance(0.1)
  T.eq(env.pb.text, "needle two", "the clip that was selected")
  T.eq(#env.keyStrokes, 1)
end)

test("changing only the other action's chord drops a half gesture", function(boot)
  local env, M = boot({pasteKeyboardShortcut = "ctrl+cmd+v"})
  local function opened() return #env.choosers > 0 and env:chooser().visible end
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0.05)
  env:config({pasteKeyboardShortcut = "ctrl+alt+v"})
  M.reloadSettings()
  T.eq(#env:liveTaps(), 1, "the tap is kept: its mask still applies")
  env:modifier(LALT, true); env:advance(0.05); env:modifier(LALT, false); env:advance(0)
  T.no(opened())
end)

test("the log: a verified file replaced or widened later is not written to when chmod fails; ⚠", function(boot)
  local env, M = boot()
  local path = DIR .. "/clipboard-manager.log"
  local before = env:get(path)
  env.files[path].perms = "rw-r--r--"
  env.fail.chmod = true
  M.pause()
  T.eq(env:get(path), before, "nothing written to the widened file")
  env:advance(2)
  T.ok(env:menuItem("⚠ the log file could not be made private"))
  env:put(path, "replaced\n", "rw-r--r--")
  M.resume()
  T.eq(env:get(path), "replaced\n", "nor to a replacing one")
end)

test("the log: a failed rotation keeps the contents, logs to the console only, ⚠ says rotation failed", function(boot)
  local big = string.rep("x", 512 * 1024 - 10)
  local env, M = boot(nil, {before = function(e)
    e:config({})
    e:put(DIR .. "/clipboard-manager.log", big, "rw-------")
    e.fail.rename[DIR .. "/clipboard-manager.log"] = true
  end})
  T.eq(env:get(DIR .. "/clipboard-manager.log"), big)
  T.eq(env.files[DIR .. "/clipboard-manager.log.1"], nil)
  T.ok(env:menuItem("⚠ the log could not be rotated: logging to the console only"))
  T.ok(#env.consoleLines > 0)
end)

test("an untrusted rebind starts no tap: check() owns every start", function(boot)
  local env, M = boot(nil, {before = function(e) e.accessibility = false end})
  T.eq(#env.taps, 0, "no start while untrusted")
  env:config({pasteKeyboardShortcut = "rcmd rcmd"})
  env:advance(2)
  T.eq(#env.taps, 0, "nor at a rebind")
  T.ok(env:menuItem("⚠ double taps need Accessibility"))
  env.accessibility = true
  env:advance(2)
  T.eq(#env:liveTaps(), 1)
  T.ok(env:liveTaps()[1].enabled)
end)

test("one holder lookup in flight across secure-input periods", function(boot)
  local env, M = boot({keyboardShortcut = "alt+v"}, {before = function(e)
    e.secureInput = true
    e.taskAsync = true
    e.taskOutput["/bin/sh"] = "/x/OldHolder\n"
  end})
  T.eq(#env.pendingTasks, 1)
  env.secureInput = false
  env:advance(2)
  env.secureInput = true
  env:advance(2)
  T.eq(#env.pendingTasks, 1, "no second lookup while the first runs")
  env.taskOutput["/bin/sh"] = "/x/NewHolder\n"
  env:finishTasks()
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while a process holds"), "the old result is ignored")
  env:advance(2)
  T.eq(#env.pendingTasks, 1, "the new period's lookup starts once the old one ended")
  env:finishTasks()
  T.ok(env:menuItem("⚠ copy shortcut ⌥V is withheld by macOS while NewHolder holds"))
end)

-- Capture ----------------------------------------------------------------------------------------------------------

test("capture: a copy is recorded with its app and saved 0600 within 2 s", function(boot)
  local env, M = boot()
  copyAndTick(env, "hello", nil, env:app("Visual Studio Code", "com.microsoft.VSCode", 77))
  local c = S(env).history:list()[1]
  T.eq(c.text, "hello")
  T.eq(c.app, "Visual Studio Code")
  T.eq(c.bundleID, "com.microsoft.VSCode")
  env:advance(2)
  T.eq(env:history().clips[1].text, "hello")
  T.eq(env.files[HISTORY].perms, "rw-------")
  T.eq(env.dirs[DIR].perms, "rwx------")
  T.eq(M.statusTable().capture.captured, 1)
end)

test("capture: whatever was on the clipboard at start is not ingested", function(boot)
  local env = boot({}, {before = function(e) e:copy("before start") end})
  env:advance(1)
  T.eq(texts(env), {})
end)

test("capture: marked and empty-types copies are never read", function(boot)
  local env, M = boot()
  copyAndTick(env, MARKER, {TEXT, CONCEALED})
  copyAndTick(env, MARKER, {})
  env:advance(2)
  T.eq(env.pb.reads, 0)
  T.eq(texts(env), {})
  local skipped = M.statusTable().capture.skipped
  T.eq(skipped.concealed, 1)
  T.eq(skipped["no-metadata"], 1)
end)

test("capture: a marker added after the text, before or during the read: never stored", function(boot)
  local env, M = boot()
  env:copy(MARKER)
  env:advance(0.5)                                       -- seen, still settling
  env:addToCopy({TEXT, CONCEALED})
  env:advance(1)
  T.eq(env.pb.reads, 0)
  env.pb.onRead = function() env.pb.onRead = nil; env:addToCopy({TEXT, CONCEALED}) end
  copyAndTick(env, MARKER)
  env:advance(4)
  T.eq(env.pb.reads, 1)
  T.eq(texts(env), {})
  T.eq(M.statusTable().capture.skipped.concealed, 2)
end)

test("capture: a clear, then the text, then the marker, at any pace of up to 0.19 s after the text: never stored", function(boot)
  for gap = 0.05, 2.4, 0.05 do
    for _, late in ipairs({0.01, 0.1, 0.19}) do
      local env = boot()
      env:advance(0.1)
      env:copy(nil, {})
      env:advance(gap)
      env:addToCopy({TEXT}, MARKER)
      env:advance(late)
      env:addToCopy({TEXT, CONCEALED})
      env:advance(4)
      T.eq(texts(env), {}, string.format("text after %.2f s, marker %.2f s later", gap, late))
      env:uninstall()
    end
  end
end)

test("capture: a copy whose types come late is kept, with the app that was in front when it was seen", function(boot)
  local env = boot()
  env:copy(nil, {}, env:app("Notes", "com.apple.Notes", 7))
  env:advance(0.5)
  env.front = env:app("Finder", "com.apple.finder", 1)
  env:advance(0.5)
  env:addToCopy({TEXT}, "late")
  env:advance(1)
  T.eq(texts(env), {"late"})
  T.eq(S(env).history:list()[1].app, "Notes")
end)

test("capture: stop and pause drop a copy that is still settling", function(boot)
  for _, how in ipairs({"stop", "pause"}) do
    local env, M = boot()
    env:copy("settling")
    env:advance(0.5)
    M[how]()
    env:advance(3)
    T.eq(texts(env), {}, how)
    M[how == "stop" and "start" or "resume"]()
    env:advance(3)
    T.eq(texts(env), {}, how .. ", then on again")
  end
end)

test("pause is saved at once", function(boot)
  local env, M = boot()
  M.pause()
  T.eq(env:history().paused, true)
end)

test("capture: our own write (a pick) is not read back", function(boot)
  local env, M = boot()
  copyAndTick(env, "a")
  copyAndTick(env, "b")
  local reads = env.pb.reads
  M.pick(S(env).history:list()[2].id)
  env:advance(0.5)
  T.eq(env.pb.reads, reads)
  T.eq(M.statusTable().capture.skipped["own-write"], 1)
  T.eq(texts(env), {"a", "b"})
end)

test("capture: a change after the types or during the read is dropped and read at the next tick", function(boot)
  local env, M = boot()
  env:copy(MARKER .. " first")
  env:advance(0.5)                                       -- seen, still settling
  env.pb.onTypes = function() env.pb.onTypes = nil; env:copy("second") end
  env:advance(0.5)
  T.eq(env.pb.reads, 0, "not read after the count moved")
  env:advance(0.5)
  T.eq(texts(env), {"second"})
  env.pb.onRead = function() env.pb.onRead = nil; env:copy("fourth") end
  copyAndTick(env, MARKER .. " third")
  T.eq(texts(env), {"second"})
  env:advance(0.5)
  T.eq(texts(env), {"fourth", "second"})
  T.eq(M.statusTable().capture.skipped.unstable, 2)
end)

test("capture: blank and non-text copies are skipped; a nil read with text offered is counted", function(boot)
  local env, M = boot()
  copyAndTick(env, "  \194\160\n")
  copyAndTick(env, nil, {"public.png"})
  copyAndTick(env, nil, {TEXT})
  T.eq(texts(env), {})
  local c = M.statusTable().capture
  T.eq(c.skipped.blank, 1)
  T.eq(c.skipped["no-text"], 2)
  T.eq(c.unavailableReads, 1)
end)

test("capture: the over-cap notice at most once a minute; the clip is not kept", function(boot)
  local env = boot()
  local big = string.rep("x", 256 * 1024 + 1)
  copyAndTick(env, big)
  copyAndTick(env, big .. "y")
  T.eq(#env.alerts, 1)
  T.contains(env.alerts[1], "Not added to the clipboard history: 256 KB (limit 256 KB)")
  env:advance(60)
  copyAndTick(env, big .. "z")
  T.eq(#env.alerts, 2)
  T.eq(texts(env), {})
end)

test("capture: a copy with a NUL is skipped and counted (it could not be saved unchanged)", function(boot)
  local env, M = boot()
  copyAndTick(env, "a\0b")
  T.eq(texts(env), {})
  T.eq(M.statusTable().capture.skipped["contains-nul"], 1)
  T.contains(M.status(), "contains-nul 1")
end)

test("round trip: every kept text comes back byte for byte after a save and a restart", function(boot)
  local originals = {"plain", 'quote " back \\ slash / ', "tab\tnew\nline\r\b\f", "ctl \1 \31 \127",
                     "é ü ש 中文 😀 \226\128\168", string.rep("é", 300)}
  local records = {{text = "with a \0 NUL"}}
  for _, t in ipairs(originals) do records[#records + 1] = {text = t} end
  local env, M = boot({}, {history = T.json.encode({schema = 1, clips = records})})
  T.eq(M.statusTable().history.droppedAtLoad, 1, "the NUL record is dropped at load")
  copyAndTick(env, "captured \\ \"x\" /\n")
  env:advance(2)
  local saved = env:get(HISTORY)
  local env2 = boot({}, {history = saved})
  local want = {"captured \\ \"x\" /\n"}
  for _, t in ipairs(originals) do want[#want + 1] = t end
  T.eq(texts(env2), want)
end)

test("pause and resume: persisted; resume takes a new baseline", function(boot)
  local env, M = boot()
  M.pause()
  T.eq(env:liveMenubars()[1].title, "📋⏸")
  copyAndTick(env, "while paused")
  T.eq(texts(env), {})
  env:advance(2)
  T.eq(env:history().paused, true)
  M.resume()
  env:advance(0.5)
  T.eq(texts(env), {}, "the copy made while paused is not ingested at resume")
  copyAndTick(env, "after resume")
  T.eq(texts(env), {"after resume"})
end)

test("pause survives a restart (a new Lua state reads it from the file)", function(boot)
  local env, M = boot()
  M.pause()
  M.stop()
  local saved = env:get(HISTORY)
  local env2, M2 = boot({}, {history = saved})
  T.ok(M2.statusTable().paused)
  T.eq(env2:liveMenubars()[1].title, "📋⏸")
end)

-- Picker and pick --------------------------------------------------------------------------------------------------

test("picker: the last maxMenuClipsCount clips; a search looks through every clip", function(boot)
  local env, M = boot({maxMenuClipsCount = 3})
  copyAndTick(env, "cm-e2e-gamma\nsecond line cm-e2e-needle")
  for i = 1, 5 do copyAndTick(env, "filler " .. i) end
  M.show()
  local c = env:chooser()
  T.ok(c.visible)
  T.eq(env:shownTexts(), {"filler 5", "filler 4", "filler 3"})
  T.eq(c._rows, 3)
  env:type("NEEDLE")
  T.eq(env:shownTexts(), {"cm-e2e-gamma"})
  T.eq(env:chooser()._choices[1].subText:match("^Terminal · just now · "), "Terminal · just now · ")
  M.show()
  T.no(c.visible, "a second press closes it")
end)

test("picker: Enter puts the clip on the clipboard and moves it to the top", function(boot)
  local env, M = boot()
  copyAndTick(env, "alpha"); copyAndTick(env, "beta"); copyAndTick(env, "gamma")
  M.show()
  env:choose(3)
  T.eq(env.pb.text, "alpha")
  T.eq(texts(env), {"alpha", "gamma", "beta"})
  T.eq(#env.keyStrokes, 0, "the copy picker never pastes")
  T.eq(#env.alerts, 0)
end)

test("pick: a failed setContents never pastes", function(boot)
  local env, M = boot()
  copyAndTick(env, "a")
  env.pb.failSet = true
  M.show("paste")
  env:choose(1)
  env:advance(2)
  T.eq(#env.keyStrokes, 0)
  T.contains(lastAlert(env), "Could not put the clip on the clipboard")
end)

local function pasteSetup(boot)
  local env, M = boot()
  local code = env:app("Code", "com.microsoft.VSCode", 4242)
  env.front = code
  copyAndTick(env, "one"); copyAndTick(env, "two")
  M.show("paste")
  return env, M, code
end

test("paste: posts ⌘V to the remembered app after the guarded readback", function(boot)
  local env, M, code = pasteSetup(boot)
  local reads = env.pb.reads
  env:choose(2)
  T.eq(#env.keyStrokes, 0, "not at once")
  env:advance(0.1)
  T.eq(#env.keyStrokes, 1)
  local k = env.keyStrokes[1]
  T.eq({k.mods, k.key, k.delay}, {{"cmd"}, "v", 20000})
  T.ok(k.app == code, "targeted at the remembered app")
  T.eq(env.pb.reads, reads + 1, "one readback")
  T.eq(#env.alerts, 0)
end)

test("a menu click on a clip copies only, never pastes", function(boot)
  local env, M, code = pasteSetup(boot)
  env:choose(1)
  env:advance(1)
  T.eq(#env.keyStrokes, 1)
  env:clickMenu("one")
  env:advance(1.5)
  T.eq(#env.keyStrokes, 1, "no second paste")
  T.eq(env.pb.text, "one")
end)

test("paste: a newer pick or a stop cancels a pending paste", function(boot)
  local env, M = pasteSetup(boot)
  env:choose(1)
  M.pick(S(env).history:list()[2].id, {paste = true, target = env.front})
  env:advance(1)
  T.eq(#env.keyStrokes, 1, "only the newer pick pastes")
  M.pick(S(env).history:list()[1].id, {paste = true, target = env.front})
  M.stop()
  env:advance(1)
  T.eq(#env.keyStrokes, 1, "the stop cancelled it")
end)

test("paste: a changed count or marked types -> no readback read, copy-only", function(boot)
  local env, M = pasteSetup(boot)
  env:choose(1)
  local reads, typeReads = env.pb.reads, env.pb.typeReads
  env:copy("someone else's copy")
  env:advance(0.1)
  T.eq(#env.keyStrokes, 0)
  T.eq(env.pb.reads, reads)
  T.eq(env.pb.typeReads, typeReads, "not even the types are read once the count moved")
  T.eq(lastAlert(env), "Copied — paste with ⌘V")
  M.show("paste")
  env:choose(1)
  reads = env.pb.reads
  env.pb.types = {TEXT, CONCEALED}
  env:advance(0.1)
  T.eq(#env.keyStrokes, 0)
  T.eq(env.pb.reads, reads, "a marked clipboard is never read")
end)

test("paste: a different readback, a focus change, no Accessibility or a gone app -> copy-only", function(boot)
  local env, M, code = pasteSetup(boot)
  env:choose(1)
  env.pb.text = "replaced without a count change"
  env:advance(0.1)
  T.eq(#env.keyStrokes, 0)
  M.show("paste"); env:choose(1)
  env.front = env:app("Finder", "com.apple.finder", 1)
  env:advance(1.2)
  T.eq(#env.keyStrokes, 0)
  T.eq(M.statusTable().picker.lastPaste.reason, "focus-elsewhere")
  env.front = code
  M.show("paste"); env:choose(1)
  env.accessibility = false
  env:advance(0.1)
  T.eq(#env.keyStrokes, 0)
  T.eq(M.statusTable().picker.lastPaste.reason, "accessibility")
  env.accessibility = true
  M.show("paste"); env:choose(1)
  code.running = false
  env:advance(0.1)
  T.eq(#env.keyStrokes, 0)
  T.eq(M.statusTable().picker.lastPaste.reason, "target-gone")
end)

test("paste: the app comes back to the front within 1 s -> pasted", function(boot)
  local env, M, code = pasteSetup(boot)
  env.front = env:app("Hammerspoon", "org.hammerspoon.Hammerspoon", 9)
  M.pick(S(env).history:list()[1].id, {paste = true, target = code})
  env:advance(0.3)
  env.front = code
  env:advance(0.1)
  T.eq(#env.keyStrokes, 1)
end)

test("paste: Hammerspoon stays in front -> copy-only after 1 s; leaving and coming back does not paste", function(boot)
  local env, M, code = pasteSetup(boot)
  local id = S(env).history:list()[1].id
  env.front = env:app("Hammerspoon", "org.hammerspoon.Hammerspoon", 9)
  M.pick(id, {paste = true, target = code})
  env:advance(1.2)
  T.eq(M.statusTable().picker.lastPaste.reason, "focus-timeout")
  env.front = env:app("Finder", "com.apple.finder", 1)
  M.pick(id, {paste = true, target = code})
  env:advance(0.2)
  env.front = code
  env:advance(1)
  T.eq(#env.keyStrokes, 0)
end)

test("paste: opening the picker again drops a pending paste", function(boot)
  local env, M = pasteSetup(boot)
  env:choose(1)
  M.show("copy")
  env:advance(1.2)
  T.eq(#env.keyStrokes, 0)
end)

test("double tap: timed by when the keys moved, not by when a busy Hammerspoon hears of it", function(boot)
  local env = boot()
  for i, down in ipairs({true, false, true, false}) do
    env.eventTime = env.time - 4 + i                     -- a second apart, delivered together
    env:modifier(LALT, down)
  end
  env:advance(0.1)
  T.eq(env:chooser(), nil)
end)

-- Delete and Clear -------------------------------------------------------------------------------------------------

test("right-click deletes at once, saves, and keeps the picker open on the same query", function(boot)
  local env, M = boot()
  copyAndTick(env, "beta one"); copyAndTick(env, "alpha"); copyAndTick(env, "beta two")
  env:advance(2)
  M.show()
  env:type("beta")
  T.eq(env:shownTexts(), {"beta two", "beta one"})
  local writes = env.writes
  env:rightClick(1)
  T.eq(env.writes, writes + 1, "saved at once")
  T.eq(texts(env), {"alpha", "beta one"})
  T.eq(env:shownTexts(), {"beta one"})
  T.ok(env:chooser().visible)
  T.eq(env:chooser():query(), "beta")
  T.eq(lastAlert(env), "Clip deleted")
  env:rightClick(0)
  T.eq(#texts(env), 2, "row 0 (not on a row) does nothing")
end)

test("right-click with saving blocked says the deletion may come back", function(boot)
  local env, M = boot({}, {history = '{"schema": 7, "clips": []}'})
  T.contains(lastAlert(env), "newer version")
  copyAndTick(env, "x")
  M.show()
  env:rightClick(1)
  T.contains(lastAlert(env), "could not be updated (blocked:newer-schema)")
  T.eq(env:get(HISTORY), '{"schema": 7, "clips": []}', "the newer file is untouched")
end)

test("Clear refreshes an open picker (no old row left) and cancels a pending paste", function(boot)
  local env, M = boot()
  copyAndTick(env, MARKER .. " older row"); copyAndTick(env, "newer")
  M.pick(S(env).history:list()[2].id, {paste = true, target = env.front})
  M.show()
  T.eq(#env:shownTexts(), 2)
  M.clear({confirm = false})
  env:advance(1)
  T.eq(#env.keyStrokes, 0, "the pending paste was cancelled")
  T.ok(env:chooser().visible)
  T.eq(env:shownTexts(), {})
  T.eq(#S(env).picker.shown, 0)
  env:rightClick(1)
  T.eq(lastAlert(env), "History cleared", "a stale row cannot act")
end)

test("a closed picker keeps no old rows after Clear; a lowered max refreshes an open one", function(boot)
  local env, M = boot()
  for i = 1, 4 do copyAndTick(env, "c" .. i) end
  M.show(); M.show()
  M.clear({confirm = false})
  T.eq(env:chooser()._choices, {})
  for i = 1, 4 do copyAndTick(env, "d" .. i) end
  M.show()
  T.eq(#env:shownTexts(), 4)
  env:config({maxMemorizedClipsCount = 2})
  env:advance(34)
  T.eq(env:shownTexts(), {"d4", "d3"})
end)

-- The chooser exists (shown once); from now on its choices() throws.
local function breakChooser(env, M, open)
  M.show()
  if not open then M.show() end
  env:chooser().choices = function() error("synthetic chooser failure") end
end

for _, open in ipairs({true, false}) do
  test("Clear purges the copies and reports honestly even when the picker refresh throws (picker "
    .. (open and "open" or "closed") .. ")", function(boot)
    local env, M = boot()
    copyAndTick(env, MARKER)
    env:put(DIR .. "/history.json.corrupt-20260101-000000", MARKER)
    breakChooser(env, M, open)
    env:clickMenu("Clear history")
    T.eq(lastAlert(env), "History cleared")
    T.eq(env.files[DIR .. "/history.json.corrupt-20260101-000000"], nil, "the known copy is purged")
    T.eq(env:history().clips, {})
    T.ok(env:chooser().deleted, "the failing picker was closed and deleted")
    M.show()
    T.ok(env:chooser().visible, "a new picker opens")
  end)
end

test("Clear still names a copy it could not remove when the picker refresh throws", function(boot)
  local env, M = boot()
  copyAndTick(env, "x")
  env:put(DIR .. "/history.json.corrupt-20260101-000000", "x")
  env.fail.remove["history.json.corrupt-20260101-000000"] = true
  breakChooser(env, M, true)
  local r = M.clear({confirm = false})
  T.eq(r.leftovers, {"history.json.corrupt-20260101-000000"})
  T.contains(lastAlert(env), "these may still hold clips: history.json.corrupt-20260101-000000")
end)

test("a delete and a settings change complete when the picker refresh throws", function(boot)
  local env, M = boot()
  for i = 1, 4 do copyAndTick(env, "c" .. i) end
  breakChooser(env, M, false)
  T.eq(M.delete(S(env).history:list()[1].id), "saved")
  T.eq(#env:history().clips, 3)
  M.show()
  env:chooser().choices = function() error("synthetic chooser failure") end
  env:config({maxMemorizedClipsCount = 2, keyboardShortcut = "ctrl+alt+v"})
  env:advance(34)
  T.eq(texts(env), {"c3", "c2"})
  T.eq(M.statusTable().shortcuts.copy.display, "⌃⌥V", "the shortcut change was applied too")
end)

test("Clear asks first, then removes every copy that may hold clips: 'History cleared'", function(boot)
  local env, M = boot()
  copyAndTick(env, MARKER)
  env:put(DIR .. "/history.json.corrupt-20260101-000000", MARKER)
  env:put(DIR .. "/history.json.sb-800feb58-WOYseV", MARKER)
  env:put(DIR .. "/.dat.nosync1f.AbC", MARKER)
  env.dialogAnswer = "Cancel"
  env:clickMenu("Clear history")
  T.eq(#texts(env), 1, "cancelled")
  env.dialogAnswer = nil
  env:clickMenu("Clear history")
  T.contains(env.dialogs[2].informative, "Delete all 1 clips")
  T.eq(texts(env), {})
  T.eq(lastAlert(env), "History cleared")
  T.eq(env:names(DIR), {"clipboard-manager.log", "config.json", "history.json"})
  T.eq(env:history().clips, {})
end)

test("Clear names a copy it could not remove and an unknown file; never 'History cleared'", function(boot)
  local env, M = boot()
  copyAndTick(env, "x")
  env:put(DIR .. "/history.json.corrupt-20260101-000000", "x")
  env.fail.remove["history.json.corrupt-20260101-000000"] = true
  env:put(DIR .. "/mystery.bin", "x")
  local r = M.clear({confirm = false})
  T.eq(r.result, "saved")
  T.eq(r.leftovers, {"history.json.corrupt-20260101-000000", "mystery.bin"})
  T.contains(lastAlert(env), "these may still hold clips: history.json.corrupt-20260101-000000, mystery.bin")
end)

test("Clear with saving blocked never touches history.json and names it", function(boot)
  local env, M = boot({}, {history = '{"schema": 9, "clips": []}'})
  local r = M.clear({confirm = false})
  T.eq(r.result, "blocked:newer-schema")
  T.eq(r.leftovers, {"history.json"})
  T.contains(r.message, "the history file was not updated (blocked:newer-schema)")
  T.eq(env:get(HISTORY), '{"schema": 9, "clips": []}')
end)

-- Load -------------------------------------------------------------------------------------------------------------

test("a corrupt history file is set aside with one alert naming the copy", function(boot)
  local env, M = boot({}, {history = "{not json " .. MARKER})
  local h = M.statusTable().history
  T.eq(h.loadNotice, "quarantined")
  T.ok(h.quarantinedAs:match("^history%.json%.corrupt%-"))
  T.contains(lastAlert(env), h.quarantinedAs)
  T.no(env:allOutput():find(MARKER, 1, true))
  copyAndTick(env, "fresh")
  env:advance(2)
  T.eq(env:history().clips[1].text, "fresh")
end)

test("a valid history file loads in order, and a lower max trims it 30 s later", function(boot)
  local records = {{text = "c3", addedAt = 3, touchedAt = 3}, {text = "c2"}, {text = "c1"}}
  local env, M = boot({maxMemorizedClipsCount = 2}, {history = T.json.encode({schema = 1, clips = records})})
  T.eq(texts(env), {"c3", "c2", "c1"})
  env:advance(34)
  T.eq(texts(env), {"c3", "c2"})
  T.eq(#env:history().clips, 2)
end)

-- Menu and status --------------------------------------------------------------------------------------------------

-- The titles of a menu, for its order.
local function titles(items)
  local out = {}
  for i, item in ipairs(items) do out[i] = item.title end
  return out
end

test("menu: everything else first, the clips last; both open items name their shortcut", function(boot)
  local env, M = boot({maxMenuClipsCount = 2})
  copyAndTick(env, "first\nmore"); copyAndTick(env, "second"); copyAndTick(env, "third")
  local items = env:menuItems()
  T.eq(titles(items), {"Status: 3 clips · capture on", "-", "Open clipboard history (copy)   left ⌥⌥",
    "Open clipboard history (copy and paste)   right ⌥⌥", "-", "Pause capture", "Clear history…", "Edit settings (config.json)", "Debug", "-",
    "third", "second"})
  T.contains(items[11].tooltip, "Terminal · just now")
  T.ok(env:menuItem("Version " .. M.VERSION))
  env:clickMenu("Open clipboard history (copy and paste)")
  T.eq(M.statusTable().picker.mode, "paste")
  T.contains(env:chooser().placeholder, "Enter pastes (to copy only, use left ⌥⌥)")
  env:clickMenu("Open clipboard history (copy)")
  T.eq(M.statusTable().picker.mode, "copy", "the other mode switches the open picker")
  T.contains(env:chooser().placeholder, "Enter copies (to also paste, use right ⌥⌥)")
  env:clickMenu("Open clipboard history (copy)")
  T.no(env:chooser().visible, "the same mode closes it")
  env:clickMenu("Show status in the Hammerspoon console")
  T.eq(env.consoleOpened, 1)
  env:clickMenu("Open log file")
  T.eq(env.opened[1].args, {"-t", DIR .. "/clipboard-manager.log"})
  env:clickMenu("Reveal history file in Finder")
  env:clickMenu("Edit settings")
  T.eq(env.opened[3].args, {"-t", CONFIG})
  env:clickMenu("Pause capture")
  T.ok(env:menuItem("Resume capture"))
end)

test("menu: a clip '-' is a selectable row (not a separator), and picks exactly '-'", function(boot)
  local env, M = boot()
  copyAndTick(env, "-")
  copyAndTick(env, "-\nsecond line")
  local items = env:menuItems()
  local first, second = items[#items - 1], items[#items]
  T.ok(first.title ~= "-" and first.title:sub(-1) == "-")
  T.ok(second.title ~= "-")
  T.ok(first.fn)
  second.fn({}, second)
  T.eq(env.pb.text, "-")
end)

test("status: a readable summary and JSON; never clip text, even at debug level", function(boot)
  local env, M = boot({logLevel = "debug"})
  copyAndTick(env, MARKER .. "\nsecond line")
  M.show()
  env:type(MARKER:sub(1, 12))
  env:choose(1)
  env:advance(1)
  M.delete(S(env).history:list()[1].id)
  copyAndTick(env, MARKER .. " again")
  M.clear({confirm = false})
  local s = M.status()
  T.contains(s, NAME .. " " .. M.VERSION .. ": running")
  T.contains(s, "shortcuts: copy left ⌥⌥ (double tap, bound, active); paste right ⌥⌥ (double tap, bound, active)")
  T.contains(s, "key watcher (flagsChanged only): enabled, re-enabled 0 times")
  T.contains(s, "capture: 2 captured")
  local j = T.json.decode(M.statusJson())
  T.eq(j.module, NAME)
  T.ok(#j.recentLog > 3)
  T.no(M.statusJson():find(MARKER, 1, true), "status JSON")
  T.no(env:allOutput():find(MARKER, 1, true), "console, log file, alerts, dialogs")
  T.contains(env:get(DIR .. "/clipboard-manager.log"), "[D] captured (added)")
end)

test("the log file is created 0600, and an existing one (and .log.1) tightened", function(boot)
  local env = boot()
  T.eq(env.files[DIR .. "/clipboard-manager.log"].perms, "rw-------")
  local env2 = boot({}, {before = function(e)
    e:mkdirs(DIR)
    e:put(DIR .. "/clipboard-manager.log", "old\n", "rw-r--r--")
    e:put(DIR .. "/clipboard-manager.log.1", "older\n", "rw-r--r--")
  end})
  T.eq(env2.files[DIR .. "/clipboard-manager.log"].perms, "rw-------")
  T.eq(env2.files[DIR .. "/clipboard-manager.log.1"].perms, "rw-------")
  T.contains(env2:get(DIR .. "/clipboard-manager.log"), "old\n", "appended to, not replaced")
end)

test("status works when the module failed to load, or was stopped by hand", function(boot)
  local env, M = boot()
  M.stop()
  T.contains(M.status(), "stopped (stopped by hand)")
  T.ok(M.statusJson():find('"started": false', 1, true))
  T.ok(env:menuItem("Try to start again"))
  local _, M2 = boot({}, {before = function()
    package.preload[NAME .. ".settings"] = function() error("boom in settings") end
  end})
  package.preload[NAME .. ".settings"] = nil
  T.contains(M2.status(), "boom in settings")
end)

T.run()
