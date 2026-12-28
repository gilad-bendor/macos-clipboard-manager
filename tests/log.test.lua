local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Log = T.require("log")

local function memoryFs(opts)
  opts = opts or {}
  local fs = {files = {}, folder = opts.folder ~= false}
  function fs.append(path, text)
    if not fs.folder then return false end
    fs.files[path] = (fs.files[path] or "") .. text
    return true
  end
  function fs.size(path) return fs.files[path] and #fs.files[path] end
  function fs.rename(from, to)
    if not fs.files[from] then return false end
    fs.files[to], fs.files[from] = fs.files[from], nil
    return true
  end
  return fs
end

local function sink()
  local s = {lines = {}}
  for _, m in ipairs({"e", "w", "i", "d"}) do s[m] = function(msg) s.lines[#s.lines + 1] = m .. ":" .. msg end end
  s.setLogLevel = function(l) s.level = l end
  return s
end

local function date() return "2026-11-22 10:00:00" end

T.test("levels: lines above the level are dropped; setLevel changes it live", function()
  local fs, sk = memoryFs(), sink()
  local log = Log.new({level = "warning", file = "/x/l.log", fs = fs, sink = sk, date = date})
  log.e("e%d", 1); log.w("w"); log.i("i"); log.d("d")
  T.eq(sk.lines, {"e:e1", "w:w"})
  T.eq(fs.files["/x/l.log"], "2026-11-22 10:00:00 [E] e1\n2026-11-22 10:00:00 [W] w\n")
  T.ok(log.setLevel("debug"))
  T.eq(sk.level, "debug")
  log.d("now")
  T.eq(sk.lines[3], "d:now")
  T.no(log.setLevel("verbose"))
  T.eq(log.level(), "debug")
end)

T.test("rotation at 512 KiB to .log.1", function()
  local fs = memoryFs()
  local log = Log.new({level = "info", file = "/x/l.log", fs = fs, date = date})
  local line = string.rep("x", 1000)
  for _ = 1, 600 do log.i(line) end
  T.ok(fs.files["/x/l.log.1"], "rotated")
  T.ok(#fs.files["/x/l.log.1"] <= Log.MAX_FILE_BYTES)
  T.ok(#fs.files["/x/l.log"] <= Log.MAX_FILE_BYTES)
end)

T.test("it never creates the folder: lines are dropped while it is missing, and kept in recent()", function()
  local fs = memoryFs({folder = false})
  local log = Log.new({level = "info", file = "/x/l.log", fs = fs, date = date})
  log.i("hello")
  T.eq(fs.files, {})
  T.eq(log.recent(), {"2026-11-22 10:00:00 [I] hello"})
  fs.folder = true
  log.i("again")
  T.eq(fs.files["/x/l.log"], "2026-11-22 10:00:00 [I] again\n")
end)

T.test("recent keeps the last 50 lines", function()
  local log = Log.new({level = "info", date = date})
  for i = 1, 60 do log.i("n%d", i) end
  local r = log.recent()
  T.eq(#r, 50)
  T.contains(r[1], "n11")
end)

T.test("a bad format never raises", function()
  local log = Log.new({level = "info", date = date})
  log.i("%d apples", "not a number")
  T.contains(log.recent()[1], "%d apples not a number")
end)

T.run()
