local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Json = T.require("json")

local function rejects(s, reason)
  local v, why = Json.decode(s)
  T.eq(v, nil, "decoded " .. s:sub(1, 40))
  if reason then T.contains(why, reason) end
end

T.test("reads what hs.json.write writes: escapes, raw non-ASCII and DEL, \\u00XX controls", function()
  local v = Json.decode('{"text":"a\\/b\\"c\\\\d\\n\\t\\b\\f\\r\\u0001\\u001f\127é\226\128\168","n":4102444800}')
  T.eq(v.text, 'a/b"c\\d\n\t\b\f\r\1\31\127é\226\128\168')
  T.eq(v.n, 4102444800)
end)

T.test("null is absent; [] and {} are an empty table; nested arrays keep their order", function()
  local v = Json.decode('{"a": null, "b": [], "c": {}, "d": [[1, 2], {"x": [true, false, null]}]}')
  T.eq(v.a, nil)
  T.eq(v.b, {})
  T.eq(v.c, {})
  T.eq(v.d[1], {1, 2})
  T.eq(v.d[2].x[1], true)
  T.eq(v.d[2].x[2], false)
end)

T.test("integers stay integers; other numbers are floats (as hs.json.decode)", function()
  local v = Json.decode('[20, -3, 20.5, 1e3, 2E-2, 0]')
  T.eq(math.type(v[1]), "integer")
  T.eq(v[2], -3)
  T.eq(v[3], 20.5)
  T.eq(math.type(v[4]), "float")
  T.eq(v[4], 1000.0)
  T.eq(v[5], 0.02)
  T.eq(math.type(v[6]), "integer")
end)

T.test("a surrogate pair is one code point", function()
  T.eq(Json.decode('"\\ud83d\\ude00"'), "😀")
  T.eq(Json.decode('"\\u00e9"'), "é")
end)

T.test("refuses lone surrogates and invalid UTF-8 (they could never be written back)", function()
  rejects('"\\ud83d"', "lone surrogate")
  rejects('"\\ude00x"', "lone surrogate")
  rejects('"\\ud83d\\u0041"', "lone surrogate")
  rejects('"\200\201"', "invalid UTF-8")
  rejects('"\237\160\128"', "invalid UTF-8")    -- an encoded surrogate
end)

T.test("refuses malformed documents, never raises", function()
  for _, s in ipairs({"", "{", "[1,", '{"a" 1}', '{"a":1,}', "[1 2]", '"abc', '"a\nb"', '"\\x"', '"\\u12G4"',
                      "tru", "nul", "-", "1.", ".5", "1e", "{} []", "{a:1}", "'x'"}) do
    rejects(s)
  end
  T.eq(select(2, Json.decode(nil)), "not a string")
end)

T.test("numbers follow the JSON grammar exactly", function()
  for _, ok in ipairs({"0", "-0", "7", "10", "0.5", "-1.25", "1e5", "1E-2", "-1.5e+3", "0e0"}) do
    T.ok(Json.decode(ok) ~= nil, ok)
  end
  for _, bad in ipairs({"01", "-01", "00", "1.e2", "1.", ".5", "+1", "1e", "1E+", "0x10", "1.5.2", "--1", "1e5e5",
                        "Infinity", "NaN", '{"schema":01,"clips":[]}'}) do
    rejects(bad)
  end
end)

T.test("shape: the container kind and member count, nulls included", function()
  local v = Json.decode('{"a": {}, "b": [], "c": {"x": null}, "d": [null], "e": [1, null, 2], "f": {"k": 1}}')
  T.eq({Json.shape(v)}, {"object", 6})
  T.eq({Json.shape(v.a)}, {"object", 0})
  T.eq({Json.shape(v.b)}, {"array", 0})
  T.eq({Json.shape(v.c)}, {"object", 1})
  T.eq(next(v.c), nil, "Lua sees an empty table")
  T.eq({Json.shape(v.d)}, {"array", 1})
  T.eq({Json.shape(v.e)}, {"array", 3})
  T.eq({Json.shape(v.f)}, {"object", 1})
  T.eq(Json.shape({}), nil, "a table it did not make")
end)

T.test("deep nesting is refused, not a crash", function()
  rejects(string.rep("[", 100000) .. string.rep("]", 100000))
end)

T.test("round-trips the history document shape", function()
  local doc = {schema = 1, savedAt = 1795361929, savedBy = "source", paused = false,
               clips = {{text = "x\n\"y\"/ ש", app = "Code", bundleID = "com.microsoft.VSCode", addedAt = 1, touchedAt = 2},
                        {text = "\0nul", addedAt = 0, touchedAt = 4102444800}}}
  T.eq(Json.decode(T.json.encode(doc)), doc)
  T.eq(Json.decode(T.json.encode(doc, true)), doc)
end)

T.run()
