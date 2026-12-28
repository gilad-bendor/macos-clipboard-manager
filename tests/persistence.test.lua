local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Fake = dofile(T.HERE .. "/fake_hs.lua")
local Persistence = T.require("persistence")
local Platform = T.require("platform")

local DIR = Fake.DIR
local PATH = DIR .. "/history.json"
local MARKER = "SYNTHETIC-CLIP-MARKER-41c2"

local function setup()
  local env = Fake.new(T):install()
  env:mkdirs(DIR)
  local P = Platform.new({hs = env.hs, io = io, os = os})
  local deps = {fs = P.fs, codec = T.require("json"), stamp = P.stamp}
  return env, P, deps
end

local function saverFor(P, doc)
  return Persistence.newSaver(PATH, {fs = P.fs, timer = P.timer, now = P.now, clock = P.clock,
                                     ensureDir = function() P.fs.ensureDir700(DIR) end},
    function() return doc() end)
end

local function test(name, fn)
  T.test(name, function()
    local env, P, deps = setup()
    local ok, err = xpcall(fn, debug.traceback, env, P, deps)
    env:uninstall()
    if not ok then error(err, 0) end
  end)
end

test("load: a missing file is an empty history, not an error", function(env, P, deps)
  local r = Persistence.load(PATH, deps)
  T.eq(r.records, {})
  T.eq(r.notice, "missing")
  T.eq(r.blocked, nil)
end)

test("load: a valid file gives its records in order and the pause state", function(env, P, deps)
  env:put(PATH, T.json.encode({schema = 1, paused = true, savedBy = "abc", clips = {{text = "b"}, {text = "a"}}}))
  local r = Persistence.load(PATH, deps)
  T.eq(r.records, {{text = "b"}, {text = "a"}})
  T.eq(r.paused, true)
  T.eq(r.savedBy, "abc")
  T.eq(r.blocked, nil)
end)

test("load: [] and {} clips are both empty", function(env, P, deps)
  for _, clips in ipairs({"[]", "{}"}) do
    env:put(PATH, '{"schema": 1, "clips": ' .. clips .. '}')
    local r = Persistence.load(PATH, deps)
    T.eq(r.records, {}, clips)
    T.eq(r.notice, nil, clips)
    T.eq(env:names(DIR), {"history.json"}, clips .. ": nothing set aside")
  end
end)

test("load: unreadable -> empty and saving blocked; never clobbered", function(env, P, deps)
  env:put(PATH, "precious")
  env.fail.read[PATH] = true
  local r = Persistence.load(PATH, deps)
  T.eq(r.blocked, "unreadable")
  T.eq(r.records, {})
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  saver:block(r.blocked)
  saver:touch()
  T.eq(saver:flush(), "blocked:unreadable")
  T.eq(env:get(PATH), "precious")
end)

test("load: over 48 MiB stays in place, undecoded, and blocks saving", function(env, P, deps)
  env:put(PATH, string.rep("x", Persistence.MAX_FILE_BYTES + 1))
  local decoded = false
  local r = Persistence.load(PATH, {fs = deps.fs, codec = {decode = function() decoded = true end}, stamp = deps.stamp})
  T.eq(r.blocked, "too-large")
  T.no(decoded, "not decoded")
  T.eq(env:names(DIR), {"history.json"})
end)

test("load: a newer schema blocks saving and is never set aside", function(env, P, deps)
  env:put(PATH, '{"schema": 2, "clips": "whatever"}')
  local r = Persistence.load(PATH, deps)
  T.eq(r.blocked, "newer-schema")
  T.eq(env:names(DIR), {"history.json"})
end)

local corrupt = {
  {"undecodable", "{not json " .. MARKER},
  {"not an object", '"' .. MARKER .. '"'},
  {"schema missing", '{"clips": []}'},
  {"schema not an integer", '{"schema": "1", "clips": []}'},
  {"schema below 1", '{"schema": 0, "clips": []}'},
  {"clips a non-empty object", '{"schema": 1, "clips": {"a": {"text": "' .. MARKER .. '"}}}'},
  {"clips a string", '{"schema": 1, "clips": "x"}'},
  {"clips missing", '{"schema": 1}'},
  {"paused not a boolean", '{"schema": 1, "clips": [], "paused": "yes"}'},
  {"schema 01 (not a JSON number)", '{"schema": 01, "clips": []}'},
  {"a number 1.e2", '{"schema": 1, "clips": [], "savedAt": 1.e2}'},
  {"clips an object whose only member is null", '{"schema": 1, "clips": {"x": null}}'},
  {"clips [null]", '{"schema": 1, "clips": [null]}'},
  {"a null among the clips", '{"schema": 1, "clips": [{"text": "' .. MARKER .. '"}, null]}'},
}
for _, c in ipairs(corrupt) do
  test("load: corrupt (" .. c[1] .. ") is set aside; its bytes survive a later save; no content in notices",
    function(env, P, deps)
      env:put(PATH, c[2])
      local r = Persistence.load(PATH, deps)
      T.eq(r.notice, "quarantined")
      T.eq(r.records, {})
      T.eq(r.blocked, nil)
      T.ok(r.quarantinedAs:match("^history%.json%.corrupt%-%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d$"), r.quarantinedAs)
      T.no(T.json.encode(r):find(MARKER, 1, true), "no content in the result")
      T.eq(env:get(DIR .. "/" .. r.quarantinedAs), c[2])
      local saver = saverFor(P, function() return {schema = 1, clips = {{text = "new"}}} end)
      saver:touch()
      T.eq(saver:flush(), "saved")
      T.eq(env:get(DIR .. "/" .. r.quarantinedAs), c[2], "the original bytes survive the save")
      T.eq(env.files[PATH].perms, "rw-------")
    end)
end

test("load: a failed quarantine rename blocks saving", function(env, P, deps)
  env:put(PATH, "{broken")
  env.fail.rename[PATH] = true
  local r = Persistence.load(PATH, deps)
  T.eq(r.blocked, "quarantine-failed")
  T.eq(env:get(PATH), "{broken")
end)

test("load: the newest 3 corrupt copies are kept (-2, -3 when the stamp repeats)", function(env, P, deps)
  env:put(DIR .. "/history.json.corrupt-20200101-000000", "old1")
  env:put(DIR .. "/history.json.corrupt-20200101-000001", "old2")
  for _ = 1, 3 do
    env:put(PATH, "{broken")
    Persistence.load(PATH, deps)
  end
  local names = env:names(DIR)
  T.eq(#names, 3, table.concat(names, ","))
  local stamp = os.date("%Y%m%d-%H%M%S")
  T.eq(names, {"history.json.corrupt-" .. stamp, "history.json.corrupt-" .. stamp .. "-2",
               "history.json.corrupt-" .. stamp .. "-3"})
end)

test("save: a precreated 0600 target; the mode verified after the write", function(env, P, deps)
  local saver = saverFor(P, function() return {schema = 1, clips = {{text = "a"}}} end)
  saver:touch()
  T.eq(saver:flush(), "saved")
  T.eq(env.files[PATH].perms, "rw-------")
  T.eq(env:history().clips[1].text, "a")
  T.eq(saver:flush(), "clean")
  T.eq(saver:state().dirty, false)
end)

test("save: a failed precreate or chmod is blocked:mode with nothing written", function(env, P, deps)
  local saver = saverFor(P, function() return {schema = 1, clips = {{text = MARKER}}} end)
  env.fail.chmod = true
  saver:touch()
  T.eq(saver:flush(), "blocked:mode")
  T.eq(env.writes, 0)
  T.no((env:get(PATH) or ""):find(MARKER, 1, true))
  env.fail.chmod = false
  env.files[PATH] = nil
  env.fail.create = true
  T.eq(saver:flush(), "blocked:mode")
  T.eq(env.writes, 0)
end)

test("save: a target that is not rw------- is fixed first, or nothing is written", function(env, P, deps)
  env:put(PATH, '{"schema":1,"clips":[]}', "rw-r--r--")
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  saver:touch()
  T.eq(saver:flush(), "saved")
  T.eq(env.files[PATH].perms, "rw-------")
  env.files[PATH].perms = "rw-r--r--"
  env.fail.chmod = true
  saver:touch()
  T.eq(saver:flush(), "blocked:mode")
  T.eq(env.writes, 1)
end)

test("save: a mode wrong after the write is failed:mode, never saved", function(env, P, deps)
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  local realWrite = env.hs.json.write
  env.hs.json.write = function(doc, path, pretty, replace)
    local ok = realWrite(doc, path, pretty, replace)
    env.files[path].perms = "rw-r--r--"
    env.fail.chmod = true
    return ok
  end
  saver:touch()
  T.eq(saver:flush(), "failed:mode")
  T.eq(saver:state().dirty, true)
end)

test("save: a failed write is failed:<code> with the old content intact", function(env, P, deps)
  env:put(PATH, '{"schema":1,"clips":[{"text":"old"}]}')
  env.fail.writeJson = true
  local saver = saverFor(P, function() return {schema = 1, clips = {{text = "new"}}} end)
  saver:touch()
  T.eq(saver:flush(), "failed:write")
  T.eq(env:history().clips[1].text, "old")
  T.eq(saver:state().lastError, "write")
end)

test("save: a deadline, not a trailing debounce (changes 1.9 s apart saved within 2 s of the first)",
  function(env, P, deps)
    local n = 0
    local saver = saverFor(P, function() return {schema = 1, clips = {{text = "v" .. n}}} end)
    n = 1; saver:touch()
    env:advance(1.9)
    T.eq(env.writes, 0)
    n = 2; saver:touch()
    env:advance(0.1)
    T.eq(env.writes, 1, "saved 2 s after the first change")
    T.eq(env:history().clips[1].text, "v2")
    env:advance(5)
    T.eq(env.writes, 1, "nothing left to save")
    T.eq(env:runningTimers(), 0)
  end)

test("save: a failed save is tried again a minute later; a new change does not wait for that", function(env, P, deps)
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  saver:touch()
  env.fail.writeJson = true
  env:advance(2)
  T.contains(saver:state().lastError, "write")
  env.fail.writeJson = false
  env:advance(58)
  T.ok(saver:state().dirty)
  env:advance(3)
  T.no(saver:state().dirty)
  env.fail.writeJson = true
  saver:touch(); env:advance(2)
  env.fail.writeJson = false
  saver:touch(); env:advance(2)
  T.no(saver:state().dirty)
end)

test("load: an empty file (created, then its first write failed) counts as missing", function(env, P, deps)
  env:mkdirs(DIR)
  env:put(PATH, "")
  local r = Persistence.load(PATH, deps)
  T.eq({r.notice, r.blocked, r.quarantinedAs}, {"missing", nil, nil})
end)

test("save: flush cancels the armed deadline", function(env, P, deps)
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  saver:touch()
  T.eq(saver:flush(), "saved")
  env:advance(3)
  T.eq(env.writes, 1)
end)

test("save: a delete or Clear on a clean history (touch, then flush) is saved and changes the file",
  function(env, P, deps)
    local clips = {{text = "a"}, {text = "b"}}
    local saver = saverFor(P, function() return {schema = 1, clips = clips} end)
    saver:touch()
    T.eq(saver:flush(), "saved")
    T.eq(saver:flush(), "clean")
    table.remove(clips, 1)
    saver:touch()
    T.eq(saver:flush(), "saved")
    T.eq(#env:history().clips, 1)
  end)

test("save: the folder is made 0700 when the file is missing", function(env, P, deps)
  env.dirs[DIR] = nil
  local saver = saverFor(P, function() return {schema = 1, clips = {}} end)
  saver:touch()
  T.eq(saver:flush(), "saved")
  T.eq(env.dirs[DIR].perms, "rwx------")
end)

-- The names of our own copies, exactly: Clear and quarantine delete these and nothing else.
local OWNED = {"history.json.corrupt-20260101-000000", "history.json.corrupt-20260101-000000-12",
               "history.json.sb-800feb58-WOYseV", ".dat.nosync1a2b.Xy9"}
local NEAR_MISSES = {"history.json.sb-not-our-file.txt", "history.json.corrupt-not-ours", ".dat.nosync-unrelated",
                     "history.json.sb-800FEB58-WOYseV", "history.json.sb-800feb58-WOY.seV", "history.json.sb--x",
                     "history.json.corrupt-20260101-0000001", "history.json.corrupt-20260101-000000-",
                     "history.json.corrupt-2026010-000000", "history.json.corrupt-20260101-000000-1a",
                     "xhistory.json.corrupt-20260101-000000", ".dat.nosync1a2b.", ".dat.nosyncZZ.x"}

T.test("the owned-name matchers: our names exactly, no near miss", function()
  for _, n in ipairs(OWNED) do
    T.ok(Persistence.isCorruptCopy(n) or Persistence.isFoundationTemp(n), n)
  end
  for _, n in ipairs(NEAR_MISSES) do
    T.no(Persistence.isCorruptCopy(n) or Persistence.isFoundationTemp(n), n)
  end
  T.eq({Persistence.isCorruptCopy("history.json.corrupt-20260101-000000-12")}, {"20260101-000000", 12})
end)

test("purgeCopies: near misses, a folder and a symlink with an owned name are never removed: leftovers",
  function(env, P, deps)
    for _, n in ipairs(NEAR_MISSES) do env:put(DIR .. "/" .. n, "x") end
    env:mkdirs(DIR .. "/history.json.corrupt-20260102-000000")
    env:put(DIR .. "/history.json.sb-abc-Link", "x")
    env.links = {[DIR .. "/history.json.sb-abc-Link"] = true}
    local r = Persistence.purgeCopies(DIR, P.fs)
    T.eq(r.removed, {})
    local want = {table.unpack(NEAR_MISSES)}
    want[#want + 1] = "history.json.corrupt-20260102-000000"
    want[#want + 1] = "history.json.sb-abc-Link"
    table.sort(want)
    T.eq(r.leftovers, want)
    for _, n in ipairs(NEAR_MISSES) do T.ok(env.files[DIR .. "/" .. n], n .. " kept") end
  end)

test("quarantine keeps near misses and non-files when it prunes old corrupt copies", function(env, P, deps)
  env:mkdirs(DIR .. "/history.json.corrupt-20000101-000000")
  env:put(DIR .. "/history.json.corrupt-not-ours", "x")
  env:put(DIR .. "/history.json.corrupt-20200101-0000001", "x")
  for _ = 1, 4 do
    env:put(PATH, "{broken")
    Persistence.load(PATH, deps)
  end
  T.ok(env.files[DIR .. "/history.json.corrupt-not-ours"])
  T.ok(env.files[DIR .. "/history.json.corrupt-20200101-0000001"])
  T.ok(env.dirs[DIR .. "/history.json.corrupt-20000101-000000"], "an empty folder with an owned name is kept")
end)

test("purgeCopies: removes the copies that may hold clips, names what is left", function(env, P, deps)
  for _, n in ipairs({"history.json", "config.json", ".DS_Store", "clipboard-manager.log",
                      "clipboard-manager.log.1", "history.json.corrupt-20260101-000000",
                      "history.json.sb-800feb58-WOYseV", ".dat.nosync1a2b.Xy9", "notes.txt"}) do
    env:put(DIR .. "/" .. n, "x")
  end
  local r = Persistence.purgeCopies(DIR, P.fs)
  T.eq(r.removed, {".dat.nosync1a2b.Xy9", "history.json.corrupt-20260101-000000", "history.json.sb-800feb58-WOYseV"})
  T.eq(r.failed, {})
  T.eq(r.leftovers, {"notes.txt"})
end)

test("purgeCopies: a failed removal is a leftover", function(env, P, deps)
  env:put(DIR .. "/history.json.corrupt-20260101-000000", "x")
  env.fail.remove["history.json.corrupt-20260101-000000"] = true
  local r = Persistence.purgeCopies(DIR, P.fs)
  T.eq(r.failed, {"history.json.corrupt-20260101-000000"})
  T.eq(r.leftovers, {"history.json.corrupt-20260101-000000"})
end)

T.run()
