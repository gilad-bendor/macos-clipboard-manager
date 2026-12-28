-- A fake Hammerspoon for the clipboard manager's glue tests: a global `hs` that records every call, over an
-- in-memory file system and a manual clock. Fake.new(T) gives an env; env:install() swaps in the global hs and
-- the io/os functions platform.lua uses (paths under /fake-home only; nothing touches the real machine),
-- env:load() requires the module as Hammerspoon would, env:advance(seconds) runs the timers.
local Fake = {}

Fake.HOME = "/fake-home"
Fake.DIR = Fake.HOME .. "/.clipboard-manager"
Fake.NAME = "clipboard-manager"
Fake.TEXT = "public.utf8-plain-text"
Fake.KEYS = {lcmd = 55, rcmd = 54, lalt = 58, ralt = 61, lctrl = 59, rctrl = 62, lshift = 56, rshift = 60}

local realOpen, realRename, realRemove, realExecute, realGetenv, realTime, realDate, realPrint =
  io.open, os.rename, os.remove, os.execute, os.getenv, os.time, os.date, print

local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = copy(v) end
  return out
end
Fake.copy = copy

local function parentOf(path) return path:match("^(.*)/[^/]+$") end
local function baseOf(path) return path:match("([^/]+)$") end
local function isFake(path) return type(path) == "string" and path:sub(1, #Fake.HOME) == Fake.HOME end

function Fake.new(T)
  local env = {
    time = 1795000000,
    files = {}, dirs = {["/"] = {perms = "rwxr-xr-x"}, [Fake.HOME] = {perms = "rwxr-xr-x"}},
    nextIno = 100,
    fail = {read = {}, rename = {}, remove = {}, create = false, chmod = false, writeJson = false, mkdir = false},
    executed = {}, writes = 0,
    timers = {},
    alerts = {}, dialogs = {}, dialogAnswer = nil, keyStrokes = {}, opened = {}, consoleOpened = 0,
    consoleLines = {}, menubars = {}, choosers = {}, accessibility = true, screenHeight = 1000,
    hotkeyStacks = {}, hotkeysCreated = 0, failEnable = {}, badKeys = {}, systemAssigned = {},
    shutdownCalls = {}, printed = {},
  }
  env.pb = {count = 0, types = {}, text = nil, reads = 0, typeReads = 0, failSet = false}

  -- File system --------------------------------------------------------------------------------------------------

  function env:mkdirs(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do
      parts[#parts + 1] = part
      local p = "/" .. table.concat(parts, "/")
      if not self.dirs[p] then self.dirs[p] = {perms = "rwx------"} end
    end
  end

  function env:put(path, content, perms)
    assert(self.dirs[parentOf(path)], "no folder for " .. path)
    self.nextIno = self.nextIno + 1
    self.files[path] = {content = content, perms = perms or "rw-------", ino = self.nextIno, mtime = math.floor(self.time)}
  end

  function env:get(path) return self.files[path] and self.files[path].content end

  function env:names(dir)
    local out = {}
    for path in pairs(self.files) do if parentOf(path) == dir then out[#out + 1] = baseOf(path) end end
    for path in pairs(self.dirs) do if parentOf(path) == dir then out[#out + 1] = baseOf(path) end end
    table.sort(out)
    return out
  end

  local function missing(path) return nil, path .. ": No such file or directory", 2 end

  local function fakeOpen(path, mode)
    if not isFake(path) then
      assert(mode == nil or mode:sub(1, 1) == "r", "a test tried to write a real file: " .. tostring(path))
      return realOpen(path, mode)
    end
    mode = mode or "r"
    if mode:sub(1, 2) == "r+" then
      local f = env.files[path]
      if not f then return missing(path) end
      return {
        seek = function() return #f.content end,
        write = function(self, s) f.content = f.content .. s; f.mtime = math.floor(env.time); return self end,
        close = function() end,
      }
    end
    if mode:sub(1, 1) == "r" then
      if env.fail.read[path] then return nil, path .. ": Permission denied", 13 end
      local f = env.files[path]
      if not f then return missing(path) end
      return {read = function() return f.content end, close = function() end}
    end
    if not env.dirs[parentOf(path)] then return missing(path) end
    if mode:sub(1, 1) == "w" and env.fail.create then return nil, path .. ": Permission denied", 13 end
    local f = env.files[path]
    if not f then
      env:put(path, "", "rw-r--r--")
      f = env.files[path]
    elseif mode:sub(1, 1) == "w" then
      f.content = ""
    end
    return {
      write = function(self, s) f.content = f.content .. s; f.mtime = math.floor(env.time); return self end,
      close = function() end,
    }
  end

  local function fakeRename(from, to)
    assert(isFake(from) and isFake(to), "a test tried to rename a real file")
    if env.fail.rename[from] then return nil, from .. ": Permission denied" end
    local f = env.files[from]
    if not f or not env.dirs[parentOf(to)] then return missing(from) end
    env.files[to], env.files[from] = f, nil
    return true
  end

  local function fakeRemove(path)
    assert(isFake(path), "a test tried to remove a real file")
    if env.fail.remove[baseOf(path)] then return nil, path .. ": Permission denied" end
    -- As C's remove(): a file, or an empty folder.
    if env.dirs[path] and #env:names(path) == 0 then
      env.dirs[path] = nil
      return true
    end
    if not env.files[path] then return missing(path) end
    env.files[path] = nil
    return true
  end

  local PERMS = {["600"] = "rw-------", ["700"] = "rwx------"}
  local function fakeExecute(cmd)
    env.executed[#env.executed + 1] = cmd
    local mode, path = cmd:match("^/bin/chmod (%d+) '(.*)'$")
    assert(mode and isFake(path), "a test tried to run: " .. tostring(cmd))
    if env.fail.chmod then return nil, "exit", 1 end
    local target = env.files[path] or env.dirs[path]
    if not target then return nil, "exit", 1 end
    target.perms = PERMS[mode]
    return true, "exit", 0
  end

  -- Clock and timers ---------------------------------------------------------------------------------------------

  local function newTimer(seconds, fn, repeating)
    local t = {at = env.time + seconds, interval = repeating and seconds or nil, fn = fn, running = true}
    function t:stop() self.running = false; return self end
    env.timers[#env.timers + 1] = t
    return t
  end

  -- Runs every due timer in time order, up to now + seconds.
  function env:advance(seconds)
    local target = self.time + seconds
    while true do
      local next
      for _, t in ipairs(self.timers) do
        if t.running and t.at <= target + 1e-9 and (not next or t.at < next.at) then next = t end
      end
      if not next then break end
      self.time = math.max(self.time, next.at)
      if next.interval then next.at = next.at + next.interval else next.running = false end
      next.fn()
    end
    self.time = target
  end

  function env:runningTimers(repeating)
    local n = 0
    for _, t in ipairs(self.timers) do
      if t.running and (repeating == nil or (t.interval ~= nil) == repeating) then n = n + 1 end
    end
    return n
  end

  -- The fake hs --------------------------------------------------------------------------------------------------

  local hs = {}
  env.hs = hs

  hs.fs = {
    attributes = function(path, name)
      local f, d = env.files[path], env.dirs[path]
      local a
      if f then
        a = {mode = "file", permissions = f.perms, size = #f.content, ino = f.ino, modification = f.mtime}
      elseif d then
        a = {mode = "directory", permissions = d.perms, size = 64, ino = 1, modification = 0}
      else
        return nil, "cannot obtain information from file '" .. path .. "': No such file or directory"
      end
      if name then return a[name] end
      return a
    end,
    symlinkAttributes = function(path)
      if env.links and env.links[path] then return {mode = "link"} end
      if env.files[path] then return {mode = "file"} end
      if env.dirs[path] then return {mode = "directory"} end
      return nil, "No such file or directory"
    end,
    mkdir = function(path)
      if env.fail.mkdir then return nil, "Permission denied" end
      if env.dirs[path] or env.files[path] then return nil, "File exists" end
      if not env.dirs[parentOf(path)] then return nil, "No such file or directory" end
      env.dirs[path] = {perms = "rwxr-xr-x"}
      return true
    end,
    dir = function(path)
      if not env.dirs[path] then error("cannot open " .. path .. ": No such file or directory") end
      local names = {".", ".."}
      for _, n in ipairs(env:names(path)) do names[#names + 1] = n end
      local i = 0
      return function() i = i + 1; return names[i] end
    end,
  }

  hs.json = {
    encode = function(v, pretty) return T.json.encode(v, pretty) end,
    decode = function(s) return T.json.decode(s) end,
    -- Foundation's atomic replacement: a new inode; an existing file's permissions are kept, a new one is 0644.
    write = function(doc, path, pretty, replace)
      if env.fail.writeJson then return false end
      if not env.dirs[parentOf(path)] then return false end
      local old = env.files[path]
      if old and not replace then return false end
      -- As the native encoder: a NUL comes out as U+2205 (probed in Hammerspoon 1.1.1).
      local text = T.json.encode(doc, pretty):gsub("\\u0000", "\226\136\133")
      env:put(path, text, old and old.perms or "rw-r--r--")
      env.writes = env.writes + 1
      return true
    end,
  }

  hs.timer = {
    doAfter = function(seconds, fn) return newTimer(seconds, fn, false) end,
    doEvery = function(seconds, fn) return newTimer(seconds, fn, true) end,
    absoluteTime = function() return env.time * 1e9 end,
    secondsSinceEpoch = function() return env.time end,
  }

  local pb = env.pb
  hs.pasteboard = {
    changeCount = function() return pb.count end,
    pasteboardTypes = function()
      pb.typeReads = pb.typeReads + 1
      if pb.onTypes then pb.onTypes() end
      return copy(pb.types)
    end,
    readString = function()
      pb.reads = pb.reads + 1
      if pb.onRead then pb.onRead() end
      return pb.text
    end,
    setContents = function(text)
      if pb.failSet then return false end
      pb.count = pb.count + 1
      pb.text, pb.types = text, {Fake.TEXT}
      return true
    end,
  }

  -- A copy by the user (or another app): a new change count, the types, the text.
  function env:copy(text, types, app)
    pb.count = pb.count + 1
    pb.text, pb.types = text, types or {Fake.TEXT}
    if app then self.front = app end
  end

  -- An app adding to the copy it already made: the change count stays (measured on macOS 27).
  function env:addToCopy(types, text)
    pb.types = types
    if text then pb.text = text end
  end

  function env:app(name, bundleID, pid)
    local a = {_name = name, _bundleID = bundleID, _pid = pid, running = true}
    function a:name() return self._name end
    function a:bundleID() return self._bundleID end
    function a:pid() return self._pid end
    function a:isRunning() return self.running end
    return a
  end
  env.front = env:app("Terminal", "com.apple.Terminal", 501)

  hs.application = {frontmostApplication = function() return env.front end}
  hs.eventtap = {keyStroke = function(mods, key, delay, app)
    env.keyStrokes[#env.keyStrokes + 1] = {mods = copy(mods), key = key, delay = delay, app = app}
  end}
  -- Event taps: started, stopped, disabled (as macOS does on a timeout); env:modifier() sends flagsChanged events.
  env.taps, env.secureInput = {}, false
  hs.eventtap.event = {types = {flagsChanged = 12, keyDown = 10, keyUp = 11}}
  hs.eventtap.isSecureInputEnabled = function() return env.secureInput end
  function hs.eventtap.new(types, fn)
    if env.failTap then return nil end
    local t = {types = copy(types), fn = fn, enabled = false, starts = 0}
    -- As Hammerspoon's: start returns the tap even when macOS refuses it (env.tapStartFails); only isEnabled tells.
    function t:start()
      self.starts = self.starts + 1
      self.stopped = nil
      if not env.tapStartFails then self.enabled = true end
      return self
    end
    function t:stop() self.enabled = false; self.stopped = true; return self end
    function t:isEnabled() return self.enabled end
    env.taps[#env.taps + 1] = t
    return t
  end
  function env:liveTaps()
    local out = {}
    for _, t in ipairs(self.taps) do if not t.stopped then out[#out + 1] = t end end
    return out
  end
  local KEY_CLASS = {[55] = "cmd", [54] = "cmd", [58] = "alt", [61] = "alt", [59] = "ctrl", [62] = "ctrl",
                     [56] = "shift", [60] = "shift"}
  -- One flagsChanged event to every enabled tap: keycode, and the flags held after it (a table, or the key's own
  -- class when down = true and flags is nil).
  function env:modifier(kc, down, flags)
    flags = flags or (down and {[KEY_CLASS[kc]] = true} or {})
    for _, t in ipairs(self.taps) do
      if t.enabled then
        local e = {getKeyCode = function() return kc end, getFlags = function() return copy(flags) end,
                   timestamp = function() return (env.eventTime or env.time) * 1e9 end}
        assert(t.fn(e) == false, "a tap callback must never consume an event")
      end
    end
  end
  -- press, release, press, release of one key: held `hold` s each, `gap` s between (defaults: a clean double).
  function env:doubleTap(kc, hold, gap, secondHold)
    hold, gap = hold or 0.1, gap or 0.15
    self:modifier(kc, true); self:advance(hold)
    self:modifier(kc, false); self:advance(gap)
    self:modifier(kc, true); self:advance(secondHold or hold)
    self:modifier(kc, false)
    self:advance(0)
  end
  hs.alert = {show = function(text) env.alerts[#env.alerts + 1] = text end}
  hs.dialog = {blockAlert = function(message, informative, one, two)
    env.dialogs[#env.dialogs + 1] = {message = message, informative = informative}
    if env.dialogAnswer ~= nil then return env.dialogAnswer end
    return one
  end}
  hs.screen = {mainScreen = function() return {frame = function() return {h = env.screenHeight} end} end}
  hs.processInfo = {version = "1.1.1-fake", processID = 9}
  hs.accessibilityState = function() return env.accessibility end
  hs.openConsole = function() env.consoleOpened = env.consoleOpened + 1 end
  -- Tasks: recorded; env.taskOutput[path] (stdout) ends the task with exit 0 and that output: at once, or at
  -- env:finishTasks() when env.taskAsync. env.taskNew = "nil" | "false" makes new() return nil / start() false.
  env.taskOutput, env.pendingTasks = {}, {}
  hs.task = {new = function(path, callback, args)
    if env.taskNew == "nil" then return nil end
    return {start = function(self)
      if env.taskNew == "false" then return false end
      env.opened[#env.opened + 1] = {path = path, args = copy(args)}
      local out = env.taskOutput[path]
      if out and callback then
        if env.taskAsync then
          env.pendingTasks[#env.pendingTasks + 1] = function() callback(0, out, "") end
        else
          callback(0, out, "")
        end
      end
      return self
    end}
  end}
  function env:finishTasks()
    local pending = self.pendingTasks
    self.pendingTasks = {}
    for _, finish in ipairs(pending) do finish() end
  end
  hs.logger = {new = function(id)
    local l = {}
    for _, m in ipairs({"e", "w", "i", "d"}) do
      l[m] = function(msg) env.consoleLines[#env.consoleLines + 1] = id .. " [" .. m .. "] " .. tostring(msg) end
    end
    l.setLogLevel = function() end
    return l
  end}

  -- hs.hotkey, as hotkey.lua in Hammerspoon keeps it: a stack of objects per idx; delete() clears the object.
  local SYMBOLS = {{"cmd", "⌘"}, {"ctrl", "⌃"}, {"alt", "⌥"}, {"shift", "⇧"}}
  hs.hotkey = {}
  function hs.hotkey.new(mods, key, fn)
    if env.badKeys[key] then error("Invalid key: " .. key) end
    local set = {}
    for _, m in ipairs(mods) do set[m] = true end
    local idx = ""
    for _, s in ipairs(SYMBOLS) do if set[s[1]] then idx = idx .. s[2] end end
    idx = idx .. key:upper()
    env.hotkeysCreated = env.hotkeysCreated + 1
    local stack = env.hotkeyStacks[idx] or {}
    env.hotkeyStacks[idx] = stack
    local hk = {idx = idx, fn = fn}
    function hk.enable(self)
      if env.failEnable[idx] then return nil end
      for i = #stack, 1, -1 do if stack[i] == self then table.remove(stack, i) end end
      self.enabled = true
      stack[#stack + 1] = self
      return self
    end
    function hk.disable(self) self.enabled = nil; return self end
    function hk.delete(self)
      for i = #stack, 1, -1 do if stack[i] == self then table.remove(stack, i) end end
      for k in pairs(self) do self[k] = nil end
    end
    stack[#stack + 1] = hk
    return hk
  end
  function hs.hotkey.getHotkeys()
    local out = {}
    for _, stack in pairs(env.hotkeyStacks) do
      for i = #stack, 1, -1 do
        if stack[i].enabled then out[#out + 1] = stack[i]; break end
      end
    end
    return out
  end
  -- As Hammerspoon's own (extensions/hs/hotkey.lua): it creates a hotkey to try it, and never deletes it.
  function hs.hotkey.assignable(mods, key)
    local probe = hs.hotkey.new(mods, key, function() end)
    return probe:enable() ~= nil
  end
  function hs.hotkey.systemAssigned(mods, key) return env.systemAssigned[key] or false end

  -- The live hotkey objects (created, not deleted).
  function env:liveHotkeys()
    local n = 0
    for _, stack in pairs(self.hotkeyStacks) do n = n + #stack end
    return n
  end
  function env:press(idx)
    local stack = self.hotkeyStacks[idx] or {}
    for i = #stack, 1, -1 do
      if stack[i].enabled then return stack[i].fn() end
    end
  end

  hs.menubar = {new = function(inMenuBar, autosaveName)
    if env.failMenubar then return nil end
    local mb = {inMenuBar = inMenuBar, autosaveName = autosaveName, deleted = false}
    function mb:setTitle(t) self.title = t; return self end
    function mb:setTooltip(t) self.tooltip = t; return self end
    function mb:setMenu(m) self.menu = m; return self end
    function mb:delete() self.deleted = true end
    env.menubars[#env.menubars + 1] = mb
    return mb
  end}
  function env:liveMenubars()
    local out = {}
    for _, mb in ipairs(self.menubars) do if not mb.deleted then out[#out + 1] = mb end end
    return out
  end
  function env:menuItems()
    local live = self:liveMenubars()
    assert(#live == 1, "expected one live menu-bar item, got " .. #live)
    local m = live[1].menu
    return type(m) == "function" and m({}) or m
  end
  local function findItem(items, prefix)
    for _, item in ipairs(items) do
      if type(item.title) == "string" and item.title:sub(1, #prefix) == prefix then return item end
      if item.menu then
        local found = findItem(item.menu, prefix)
        if found then return found end
      end
    end
  end
  function env:menuItem(prefix) return findItem(self:menuItems(), prefix) end
  function env:clickMenu(prefix)
    local item = assert(self:menuItem(prefix), "no menu item " .. prefix)
    return item.fn({}, item)
  end

  -- hs.chooser, as HSChooser.m behaves: show() runs the query callback; choosing hides, then completes with the
  -- row; hiding otherwise completes with nil.
  hs.chooser = {new = function(completion)
    local c = {completion = completion, _choices = {}, _query = "", visible = false, deleted = false}
    -- Every refill selects the first row again (measured in Hammerspoon 1.1.1); 0 when there is none.
    function c:choices(t) self._choices = t; self._selected = #t > 0 and 1 or 0; return self end
    function c:query(...)
      if select("#", ...) == 0 then return self._query end
      self._query = (...) or ""
      return self
    end
    function c:queryChangedCallback(fn) self.onQuery = fn; return self end
    function c:rightClickCallback(fn) self.onRightClick = fn; return self end
    function c:placeholderText(t) self.placeholder = t; return self end
    function c:searchSubText(b) self.subTextSearch = b; return self end
    function c:rows(n) if n == nil then return self._rows end; self._rows = n; return self end
    function c:show() self.visible = true; if self.onQuery then self.onQuery(self._query) end; return self end
    function c:hide()
      if not self.visible then return self end
      self.visible = false
      if not self.choosing then self.completion(nil) end
      return self
    end
    function c:isVisible() return self.visible end
    function c:selectedRow(row)
      if row == nil then return self._selected or 1 end
      self._selected = row
      return self._selected
    end
    function c:delete() self.deleted = true; self.visible = false end
    env.choosers[#env.choosers + 1] = c
    return c
  end}
  function env:chooser()
    return self.choosers[#self.choosers]
  end
  function env:type(q)
    local c = self:chooser()
    c._query = q
    c.onQuery(q)
  end
  function env:choose(row)
    local c = self:chooser()
    local choice = copy(c._choices[row])
    c.choosing = true
    c:hide()
    c.choosing = false
    c.completion(choice)
  end
  function env:rightClick(row) self:chooser().onRightClick(row) end
  function env:shownTexts()
    local out = {}
    for i, ch in ipairs(self:chooser()._choices) do out[i] = ch.text end
    return out
  end

  function env:userShutdown()
    hs.shutdownCallback = function() env.shutdownCalls[#env.shutdownCalls + 1] = "user" end
  end

  -- Install / load -----------------------------------------------------------------------------------------------

  function env:install()
    rawset(_G, "hs", hs)
    io.open, os.rename, os.remove, os.execute = fakeOpen, fakeRename, fakeRemove, fakeExecute
    os.getenv = function(name) if name == "HOME" then return Fake.HOME end return realGetenv(name) end
    os.time = function(t) if t then return realTime(t) end return math.floor(env.time) end
    os.date = function(fmt, t) return realDate(fmt, t or math.floor(env.time)) end
    package.preload["hs.ipc"] = function() env.ipcLoaded = true; return {} end
    rawset(_G, "print", function(...)
      local parts = {}
      for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
      env.printed[#env.printed + 1] = table.concat(parts, "\t")
    end)
    return self
  end

  function env:uninstall()
    rawset(_G, "hs", nil)
    rawset(_G, "print", realPrint)
    io.open, os.rename, os.remove, os.execute, os.getenv, os.time, os.date =
      realOpen, realRename, realRemove, realExecute, realGetenv, realTime, realDate
  end

  -- A fresh Lua state as far as the module can tell: its package.loaded entries are dropped first.
  function env:load()
    for k in pairs(package.loaded) do
      if k == Fake.NAME or k:sub(1, #Fake.NAME + 1) == Fake.NAME .. "." then package.loaded[k] = nil end
    end
    self.M = require(Fake.NAME)
    return self.M
  end

  -- config.json as the user writes it; {} is an object (the codec would write []).
  function env:config(values)
    self:mkdirs(Fake.DIR)
    local text = next(values) == nil and "{}" or T.json.encode(values, true)
    self:put(Fake.DIR .. "/config.json", text, "rw-------")
  end

  function env:history()
    local text = self:get(Fake.DIR .. "/history.json")
    return text and T.json.decode(text)
  end

  -- Every line any sink got: print, the console logger, the log file, the alerts, the dialogs.
  function env:allOutput()
    local parts = {table.concat(self.printed, "\n"), table.concat(self.consoleLines, "\n"), self:get(Fake.DIR .. "/clipboard-manager.log") or "",
                   self:get(Fake.DIR .. "/clipboard-manager.log.1") or "", table.concat(self.alerts, "\n")}
    for _, d in ipairs(self.dialogs) do parts[#parts + 1] = d.message .. "\n" .. d.informative end
    return table.concat(parts, "\n")
  end

  return env
end

return Fake
