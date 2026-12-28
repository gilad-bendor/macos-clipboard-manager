local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local History = T.require("history")
local f = T.require("fold").new(T.require("casefold_data"))

local clock = 1000
local function new(opts)
  opts = opts or {}
  opts.now = opts.now or function() return clock end
  opts.fold = opts.fold or f.fold
  return History.new(opts)
end
local function texts(h, limit)
  local out = {}
  for i, c in ipairs(h:list(limit)) do out[i] = c.text end
  return out
end

T.test("add: most recent first", function()
  local h = new()
  h:add("a"); h:add("b"); h:add("c")
  T.eq(texts(h), {"c", "b", "a"})
  T.eq(h:count(), 3)
end)

T.test("add: a re-copy moves the clip to the top, keeps its id and addedAt, updates the app", function()
  local h = new()
  local a = h:add("a", {app = "One", bundleID = "x.one"})
  h:add("b")
  clock = 2000
  local again, how, evicted = h:add("a", {app = "Two", bundleID = "x.two"})
  T.eq(how, "moved")
  T.eq(again.id, a.id)
  T.eq(again.app, "Two")
  T.eq(again.addedAt, 1000)
  T.eq(again.touchedAt, 2000)
  T.eq(evicted, {})
  T.eq(texts(h), {"a", "b"})
  clock = 1000
end)

T.test("dedupe is by exact bytes", function()
  local h = new()
  h:add("foo"); h:add("foo\n"); h:add("Foo")
  T.eq(h:count(), 3)
end)

T.test("touch (a pick) moves to the top; unknown id is nil", function()
  local h = new()
  local a = h:add("a"); h:add("b")
  T.eq(h:touch(a.id).text, "a")
  T.eq(texts(h), {"a", "b"})
  T.eq(h:touch(999), nil)
end)

T.test("remove and clear", function()
  local h = new()
  local a = h:add("a"); h:add("b")
  T.ok(h:remove(a.id))
  T.no(h:remove(a.id))
  T.eq(texts(h), {"b"})
  T.eq(h:clear(), 1)
  T.eq(h:count(), 0)
  T.eq(h:totalBytes(), 0)
  h:add("b")
  T.eq(h:count(), 1, "a cleared text can come back")
end)

T.test("the count limit evicts the oldest; setMax returns the dropped, oldest first", function()
  local h = new({max = 3})
  h:add("1"); h:add("2"); h:add("3")
  local _, _, evicted = h:add("4")
  T.eq(#evicted, 1)
  T.eq(evicted[1].text, "1")
  local dropped = h:setMax(1)
  T.eq({dropped[1].text, dropped[2].text}, {"2", "3"})
  T.eq(texts(h), {"4"})
  T.eq(h:evictedByBudget(), 0, "count evictions are not budget evictions")
end)

T.test("storedSize: escapes as the real codec, plus the record overhead", function()
  T.eq(History.storedSize({text = "abc"}), 3 + 96)
  T.eq(History.storedSize({text = '"\\/'}), 6 + 96)
  T.eq(History.storedSize({text = "\n\t\b\f\r"}), 10 + 96)
  T.eq(History.storedSize({text = "\1\31"}), 12 + 96)
  T.eq(History.storedSize({text = "é", app = "A/B", bundleID = "x"}), 2 + 4 + 1 + 96)
end)

T.test("storedSize bounds the encoded record (escape-heavy texts, two max times)", function()
  for _, text in ipairs({"plain", string.rep('"\\/\n\1', 50), "é\226\128\168\127", string.rep("\0", 10)}) do
    local rec = {text = text, app = "App/\"x\"", bundleID = "com.x/y", addedAt = History.MAX_TIME,
                 touchedAt = History.MAX_TIME}
    T.ok(#T.json.encode(rec) + 1 <= History.storedSize(rec), "record with " .. #text .. " bytes")
  end
end)

T.test("the budget counts serialized bytes, with the envelope reserve, and counts its evictions", function()
  local per = History.storedSize({text = string.rep("x", 100)})
  local h = new({maxTotalBytes = History.ENVELOPE_RESERVE + per * 3})
  for i = 1, 3 do h:add(string.rep(tostring(i), 100)) end
  T.eq(h:count(), 3)
  h:add(string.rep("4", 100))
  T.eq(h:count(), 3)
  T.eq(h:evictedByBudget(), 1)
  T.eq(texts(h)[3], string.rep("2", 100))
  -- escape-heavy text costs more of the budget
  local _, _, evicted = h:add(string.rep("\n", 100))
  T.eq(#evicted, 2, "100 newlines take 200 bytes: more than one plain clip's room")
  T.ok(h:totalBytes() <= h:budget())
end)

T.test("the budget never evicts the newest clip", function()
  local h = new({maxTotalBytes = 300})
  h:add(string.rep("y", 1000))
  T.eq(h:count(), 1)
end)

T.test("metadata over 256 bytes, or not a string, is dropped", function()
  local h = new()
  local c = h:add("a", {app = string.rep("x", 257), bundleID = 5})
  T.eq(c.app, nil)
  T.eq(c.bundleID, nil)
  c = h:add("b", {app = string.rep("x", 256)})
  T.eq(#c.app, 256)
end)

T.test("search: every clip's whole text, mid-line, case-insensitive; empty query lists", function()
  local h = new()
  h:add("cm-e2e-gamma\nsecond line cm-e2e-NEEDLE")
  for i = 1, 30 do h:add("filler " .. i) end
  h:add("ÉCOLE Straße")
  T.eq(#h:search("needle"), 1)
  T.eq(h:search("NEEDLE")[1].text:sub(1, 12), "cm-e2e-gamma")
  T.eq(#h:search("école strasse"), 1)
  T.eq(#h:search("filler", 5), 5)
  T.eq(#h:search(""), 32)
  T.eq(#h:search("", 20), 20)
  T.eq(#h:search("%d"), 0, "a plain find, not a pattern")
end)

T.test("toRecords and fromRecords round-trip in LRU order", function()
  local h = new()
  h:add("a", {app = "A", bundleID = "x.a"}); h:add("b")
  local h2, p = History.fromRecords(h:toRecords(), {now = function() return clock end, fold = f.fold, isBlank = f.isBlank})
  T.eq(texts(h2), {"b", "a"})
  T.eq(h2:list()[2].app, "A")
  T.no(p.changed)
  T.eq(h2:search("A")[1].text, "a", "folded at load")
end)

T.test("fromRecords: invalid and duplicate records dropped, times clamped, metadata checked", function()
  local recs = {
    {text = "ok", addedAt = 5, touchedAt = 6},
    {text = "ok", addedAt = 1, touchedAt = 1},
    {text = "   "},
    {text = 42},
    "not a record",
    {text = string.rep("z", 11)},
    {text = "times", addedAt = -7, touchedAt = 9e18},
    {text = "bad time", addedAt = "yesterday", touchedAt = 12.7},
    {text = "meta", app = string.rep("a", 300), bundleID = {}},
  }
  local h, p = History.fromRecords(recs, {now = function() return 777 end, fold = f.fold, isBlank = f.isBlank,
                                          maxClipBytes = 10})
  T.eq(texts(h), {"ok", "times", "bad time", "meta"})
  T.eq(p.invalid, 4)
  T.eq(p.duplicate, 1)
  local byText = {}
  for _, c in ipairs(h:list()) do byText[c.text] = c end
  T.eq({byText.ok.addedAt, byText.ok.touchedAt}, {5, 6})
  T.eq({byText.times.addedAt, byText.times.touchedAt}, {0, History.MAX_TIME})
  T.eq({byText["bad time"].addedAt, byText["bad time"].touchedAt}, {777, 12})
  T.eq(math.type(byText["bad time"].touchedAt), "integer")
  T.eq(byText.meta.app, nil)
  T.eq(p.metaDropped, 1)
  T.ok(p.timesFixed >= 2)
  T.ok(p.changed)
end)

T.test("fromRecords drops a text with a NUL, counted, and metadata with a NUL", function()
  local h, p = History.fromRecords({{text = "a\0b"}, {text = "ok", app = "x\0y"}},
    {now = function() return 0 end, fold = f.fold, isBlank = f.isBlank})
  T.eq(texts(h), {"ok"})
  T.eq(p.nul, 1)
  T.eq(h:list()[1].app, nil)
  T.ok(p.changed)
end)

T.test("fromRecords applies the count and the budget", function()
  local recs = {}
  for i = 1, 10 do recs[i] = {text = "clip " .. i, addedAt = i, touchedAt = i} end
  local h, p = History.fromRecords(recs, {max = 4, now = function() return 0 end, fold = f.fold})
  T.eq(texts(h), {"clip 1", "clip 2", "clip 3", "clip 4"})
  T.eq(p.trimmed, 6)
  T.eq(h:evictedByBudget(), 0)
end)

T.run()
