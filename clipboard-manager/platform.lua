-- The real adapters (glue): every effect the other modules have on the machine goes through here.
--
-- Platform.new{hs, io, os} -> p with:
--   p.dir, p.historyPath, p.configPath, p.logPath
--   p.fs        the persistence fs contract (persistence.lua), plus append, stat
--   p.codec     {encode, decode}  (hs.json, protected)
--   p.timer     {after(seconds, fn), every(seconds, fn)} -> hs.timer objects (callers keep them referenced)
--   p.pasteboard {changeCount, types, readString, setContents}
--   p.frontmostApp(), p.appInfo(app), p.screenHeight(), p.accessibility(), p.keyStroke(...)
--   p.alert(text), p.confirm(message, informative, ok, cancel), p.open(args), p.openConsole()
--   p.now(), p.clock(), p.stamp()
-- io and os are injected too, so the tests run this very file against a fake file system.
local Platform = {}

function Platform.new(opts)
  local hs, io, os = opts.hs, opts.io, opts.os
  local p = {}
  local home = os.getenv("HOME") or ""
  p.dir = home .. "/.clipboard-manager"
  p.historyPath = p.dir .. "/history.json"
  p.configPath = p.dir .. "/config.json"
  p.logPath = p.dir .. "/clipboard-manager.log"
  p.tasks = {}

  local function quote(path)
    return "'" .. path:gsub("'", "'\\''") .. "'"
  end

  local function isMissingError(err)
    return type(err) == "string" and err:find("No such file or directory", 1, true) ~= nil
  end

  local function attributes(path)
    local ok, a, err = pcall(hs.fs.attributes, path)
    if not ok then return nil, "stat", false end
    if not a then return nil, "stat", isMissingError(err) end
    return a
  end

  local function chmod(mode, path)
    local ok, how, code = os.execute("/bin/chmod " .. mode .. " " .. quote(path))
    if ok == true or (how == "exit" and code == 0) then return true end
    return false, "chmod"
  end

  local fs = {}
  p.fs = fs

  function fs.read(path)
    local f, err, errno = io.open(path, "rb")
    if not f then return nil, "read", errno == 2 or isMissingError(err) end
    local ok, content = pcall(f.read, f, "a")
    f:close()
    if not ok or content == nil then return nil, "read", false end
    return content
  end

  function fs.size(path)
    local a, code, missing = attributes(path)
    if not a then return nil, code, missing end
    return a.size
  end

  function fs.mode(path)
    local a, code, missing = attributes(path)
    if not a then return nil, code, missing end
    if a.mode ~= "file" then return a.mode end
    return a.permissions
  end

  -- The entry itself (lstat): "file", "directory", "link", ... or nil when absent.
  function fs.kind(path)
    local ok, a = pcall(hs.fs.symlinkAttributes, path)
    if ok and type(a) == "table" then return a.mode end
    return nil
  end

  function fs.stat(path)
    local a, code, missing = attributes(path)
    if not a then return nil, code, missing end
    return {ino = a.ino, size = a.size, modification = a.modification, mode = a.mode}
  end

  function fs.create600(path)
    local f = io.open(path, "w")
    if not f then return false, "create" end
    f:close()
    return chmod("600", path)
  end

  function fs.chmod600(path) return chmod("600", path) end

  -- One atomic replacement (Foundation's NSDataWritingAtomic): the file is the old or the new snapshot.
  function fs.writeJson(path, doc)
    local ok, result = pcall(hs.json.write, doc, path, false, true)
    if not ok then return false, "encode" end
    if result ~= true then return false, "write" end
    return true
  end

  function fs.rename(from, to)
    local ok, err = os.rename(from, to)
    if not ok then return false, "rename", err end
    return true
  end

  function fs.remove(path)
    local ok = os.remove(path)
    if not ok then return false, "remove" end
    return true
  end

  function fs.list(dir)
    local ok, names = pcall(function()
      local out = {}
      for name in hs.fs.dir(dir) do
        if name ~= "." and name ~= ".." then out[#out + 1] = name end
      end
      return out
    end)
    if not ok then return nil, "list" end
    table.sort(names)
    return names
  end

  local function ensureOneDir(dir)
    local a = attributes(dir)
    if a then
      if a.mode ~= "directory" then return false, "not-a-directory" end
      if a.permissions == "rwx------" then return true end
      return chmod("700", dir)
    end
    local ok, made = pcall(hs.fs.mkdir, dir)
    if not (ok and made) then return false, "mkdir" end
    return chmod("700", dir)
  end

  -- ~/.clipboard-manager/, 0700, made so if it was not.
  function fs.ensureDir700(dir) return ensureOneDir(dir) end

  -- Appends to an existing file only (never creates one: the log is created 0600 by create600).
  function fs.append(path, text)
    local f = io.open(path, "r+")
    if not f then return false end
    local ok = f:seek("end") and f:write(text)
    f:close()
    return ok ~= nil and ok ~= false
  end

  p.codec = {}
  function p.codec.decode(text)
    local ok, value = pcall(hs.json.decode, text)
    if ok then return value end
    return nil, "undecodable"
  end
  function p.codec.encode(value, pretty)
    local ok, text = pcall(hs.json.encode, value, pretty)
    if ok then return text end
    return nil, "unencodable"
  end

  p.timer = {
    after = function(seconds, fn) return hs.timer.doAfter(seconds, fn) end,
    every = function(seconds, fn) return hs.timer.doEvery(seconds, fn) end,
  }

  p.pasteboard = {
    changeCount = function() return hs.pasteboard.changeCount() end,
    types = function() return hs.pasteboard.pasteboardTypes() end,
    readString = function() return hs.pasteboard.readString() end,
    setContents = function(text) return hs.pasteboard.setContents(text) end,
  }

  function p.frontmostApp()
    local ok, app = pcall(hs.application.frontmostApplication)
    if ok then return app end
    return nil
  end

  -- --> {name, bundleID, pid} (each may be nil), never raises
  function p.appInfo(app)
    if not app then return {} end
    local function get(method)
      local ok, v = pcall(function() return app[method](app) end)
      if ok then return v end
    end
    return {name = get("name"), bundleID = get("bundleID"), pid = get("pid")}
  end

  function p.appIsRunning(app)
    local ok, v = pcall(function() return app:isRunning() end)
    return ok and v == true
  end

  function p.screenHeight()
    local ok, h = pcall(function() return hs.screen.mainScreen():frame().h end)
    if ok and type(h) == "number" then return h end
    return 900
  end

  function p.accessibility() return hs.accessibilityState(false) == true end

  function p.secureInputEnabled()
    local ok, on = pcall(hs.eventtap.isSecureInputEnabled)
    return ok and on == true
  end

  -- The name of the process holding secure input (IOConsoleUsers' kCGSSessionSecureInputPID), found by a task:
  -- callback(name | nil), later, or at once with nil when the task cannot be made or started. Never raises.
  local HOLDER_SCRIPT = "pid=$(/usr/sbin/ioreg -l -w 0 -d 1 -c IOConsoleUsers"
    .. " | /usr/bin/sed -n 's/.*\"kCGSSessionSecureInputPID\"=\\([0-9]*\\).*/\\1/p' | /usr/bin/head -1)"
    .. ' && [ -n "$pid" ] && /bin/ps -o comm= -p "$pid"'
  function p.secureInputHolder(callback)
    local task
    local okNew, made = pcall(hs.task.new, "/bin/sh", function(code, out)
      if task then p.tasks[task] = nil end
      local name = code == 0 and type(out) == "string" and out:match("([^/\n]+)%s*$") or nil
      callback(name)
    end, {"-c", HOLDER_SCRIPT})
    if not okNew or not made then
      callback(nil)
      return false
    end
    task = made
    p.tasks[task] = true
    local okStart, started = pcall(function() return task:start() end)
    if not okStart or not started then
      p.tasks[task] = nil
      callback(nil)
      return false
    end
    return true
  end

  function p.keyStroke(mods, key, delayMicroseconds, app)
    hs.eventtap.keyStroke(mods, key, delayMicroseconds, app)
  end

  function p.alert(text) return hs.alert.show(text, 4) end

  function p.confirm(message, informative, okButton, cancelButton)
    return hs.dialog.blockAlert(message, informative, okButton, cancelButton, "warning") == okButton
  end

  -- /usr/bin/open with these arguments; the task stays referenced until it ends.
  function p.open(args)
    local task
    task = hs.task.new("/usr/bin/open", function() p.tasks[task] = nil end, args)
    p.tasks[task] = true
    task:start()
  end

  function p.openConsole() hs.openConsole(true) end

  function p.now() return os.time() end
  function p.clock()
    local ok, ns = pcall(hs.timer.absoluteTime)
    if ok and type(ns) == "number" then return ns / 1e9 end
    return os.clock()
  end
  function p.stamp() return os.date("%Y%m%d-%H%M%S") end
  function p.date(fmt, t) return os.date(fmt, t) end

  function p.ownPid()
    return type(hs.processInfo) == "table" and hs.processInfo.processID or nil
  end

  function p.hammerspoonVersion()
    return type(hs.processInfo) == "table" and hs.processInfo.version or nil
  end

  return p
end

return Platform
