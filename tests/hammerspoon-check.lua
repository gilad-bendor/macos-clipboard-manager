-- Read-only checks of the clipboard manager against Hammerspoon's real codec (hs.json), run INSIDE Hammerspoon
-- through its CLI. It loads the pure sources with loadfile (never require: nothing is registered in the running
-- Hammerspoon), creates no object, timer or file, and returns a report. Each check stays well under a second.
-- A failing check raises "FAIL: ...", so `hs -c` exits non-zero (65).
--
--   HS=/Applications/Hammerspoon.app/Contents/Frameworks/hs/hs
--   CHECK=$PWD/tests/hammerspoon-check.lua SRC=$PWD        (from the repo's root)
--   $HS -c "return dofile('$CHECK').sizes('$SRC', 262144)"          -- storedSize bounds the real encoding; timings
--   $HS -c "return dofile('$CHECK').parity('$SRC')"                 -- hs.json.encode + json.lua give back the original
--   $HS -c "return dofile('$CHECK').compile('$SRC')"                -- every source compiles under Hammerspoon's Lua
local Check = {}

local MODULE = "clipboard-manager"

local function pure(src, stem)
  return assert(loadfile(src .. "/" .. MODULE .. "/" .. stem .. ".lua"))()
end

local function readFile(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

local function same(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

-- #hs.json.encode(record) + 1 (the separator) <= History.storedSize(record) for escape-heavy records, and a full
-- document stays under its budget (budgetBytes: a fraction of the real 16 MiB, same arithmetic), with timings.
function Check.sizes(src, budgetBytes)
  local History = pure(src, "history")
  local Fold = pure(src, "fold")
  local fold = Fold.new(pure(src, "casefold_data")).fold
  local samples = {
    "plain text", '"quoted" \\back\\slash/slash/', "\n\r\t\b\f", "\1\2\3\27\31", "\127 DEL and é ü ש 中文 😀",
    "\226\128\168 U+2028 \226\128\169 U+2029", string.rep('"\\/\n\1', 64), string.rep("é", 100),
  }
  local worst = math.huge
  for _, text in ipairs(samples) do
    for _, app in ipairs({false, "App \"/\\\" name", string.rep("/", 256)}) do
      local rec = {text = text, app = app or nil, bundleID = app and "com.x/y" or nil, addedAt = History.MAX_TIME,
                   touchedAt = History.MAX_TIME}
      local slack = History.storedSize(rec) - (#hs.json.encode(rec) + 1)
      if slack < 0 then error("FAIL: storedSize under the real encoding by " .. -slack .. " bytes", 0) end
      worst = math.min(worst, slack)
    end
  end

  local h = History.new({maxTotalBytes = budgetBytes, max = 1000000, fold = fold})
  local i = 0
  while h:evictedByBudget() == 0 do
    i = i + 1
    h:add(samples[(i % #samples) + 1] .. " #" .. i .. string.rep("\"/\n", i % 7))
  end
  local doc = {schema = 1, savedAt = History.MAX_TIME, savedBy = "1a2b3c4d5e6f", paused = false, clips = h:toRecords()}
  local Json = pure(src, "json")
  local t0 = hs.timer.absoluteTime()
  local text = hs.json.encode(doc)
  local t1 = hs.timer.absoluteTime()
  local decoded = assert(Json.decode(text))
  local t2 = hs.timer.absoluteTime()
  for _, r in ipairs(decoded.clips) do fold(r.text) end
  local t3 = hs.timer.absoluteTime()
  if #text > budgetBytes then
    error("FAIL: a full document is " .. #text .. " bytes, over its budget of " .. budgetBytes, 0)
  end
  local scale = History.MAX_TOTAL_BYTES / budgetBytes
  local ms = function(ns) return ns / 1e6 end
  return string.format("ok: storedSize >= encoded record + 1 for %d records (min slack %d B); a full document of " ..
    "%d clips is %d of %d budget bytes (%.1f%%); hs.json.encode %.1f ms, json.lua decode %.1f ms, fold %.1f ms; " ..
    "extrapolated to 16 MiB: encode %.0f ms, decode %.0f ms, fold %.0f ms (%s)",
    #samples * 3, worst, h:count(), #text, budgetBytes, 100 * #text / budgetBytes,
    ms(t1 - t0), ms(t2 - t1), ms(t3 - t2), ms(t1 - t0) * scale, ms(t2 - t1) * scale, ms(t3 - t2) * scale, _VERSION)
end

-- A save and a load give back exactly the original Lua data: hs.json.encode (what hs.json.write writes), then
-- json.lua (the history's decoder), compared with the ORIGINAL (not with a second decoder), for every kind of text
-- the module keeps. A NUL is the one exception, shown here: the module refuses texts with one (capture_policy.lua).
-- Also times json.lua on the largest history the settings allow (1,000 clips).
function Check.parity(src)
  local Json = pure(src, "json")
  local docs = {
    {schema = 1, savedAt = 4102444800, savedBy = "source", paused = false, clips = {}},
    {s = '"\\/\n\r\t\b\f\1\31\127', u = "é ü ש 中文 😀 \226\128\168", n = {0, -1, 20, 4102444800, 1.5, -2.25e-3}},
    {nested = {{a = {true, false}}}},
  }
  local clips = {}
  for i = 1, 1000 do
    clips[i] = {text = "clip " .. i .. " \"quoted\" /path/\n" .. string.rep("é", i % 13) .. string.char(1 + i % 31),
                app = "Terminal", bundleID = "com.apple.Terminal", addedAt = 1795000000 + i, touchedAt = 1795000000 + i}
  end
  local big = {schema = 1, savedAt = 1795000000, savedBy = "source", paused = true, clips = clips}
  docs[#docs + 1] = big
  for i, doc in ipairs(docs) do
    local mine, why = Json.decode(hs.json.encode(doc))
    if not same(mine, doc) then error("FAIL: document " .. i .. " does not come back unchanged (" .. tostring(why) .. ")", 0) end
  end
  local nul = Json.decode(hs.json.encode({text = "a\0b"}))
  local nulChanged = not (nul and nul.text == "a\0b")
  local text = hs.json.encode(big)
  local t0 = hs.timer.absoluteTime()
  Json.decode(text)
  local t1 = hs.timer.absoluteTime()
  return string.format("ok: %d documents come back unchanged; a NUL %s; 1,000 clips (%d bytes): json.lua %.1f ms (%s)",
    #docs, nulChanged and "does not (why the module refuses it)" or "DOES come back (the refusal could go)", #text,
    (t1 - t0) / 1e6, _VERSION)
end

-- Every source compiles under Hammerspoon's own Lua (load(text, name): its error, or ok).
function Check.compile(src)
  local dir = src .. "/" .. MODULE
  local out, n = {}, 0
  for name in hs.fs.dir(dir) do
    if name:match("%.lua$") then
      n = n + 1
      local fn, err = load(readFile(dir .. "/" .. name), "=" .. MODULE .. "/" .. name)
      if not fn then out[#out + 1] = name .. ": " .. tostring(err) end
    end
  end
  if #out > 0 then error("FAIL:\n" .. table.concat(out, "\n"), 0) end
  return "ok: " .. n .. " sources compile under " .. _VERSION
end

return Check
