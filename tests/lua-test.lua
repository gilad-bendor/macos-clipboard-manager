-- The clipboard manager's Lua test harness: a tiny runner, assertions, and a JSON codec that reads and writes like
-- hs.json (null -> absent, [] and {} -> an empty table, "/" escaped as "\/", non-ASCII raw).
--
-- A suite: local T = dofile(<this folder> .. "/lua-test.lua"); T.test("name", fn) ...; T.run()
-- Run them all: tests/run.sh. One: lua tests/<suite>.test.lua (from any folder)
local T = {}

T.HERE = (arg[0]:match("^(.*)/[^/]*$") or ".")
T.SRC = T.HERE .. "/.."
T.MODULE = "clipboard-manager"
package.path = T.SRC .. "/?.lua;" .. T.SRC .. "/?/init.lua;" .. package.path

function T.require(stem) return require(T.MODULE .. "." .. stem) end

-- The sources set no globals (Hammerspoon's own hs.shutdownCallback is a field, not a global).
setmetatable(_G, {__newindex = function(_, k) error("assignment to an undeclared global: " .. tostring(k), 2) end})

local tests = {}
function T.test(name, fn) tests[#tests + 1] = {name = name, fn = fn} end

local function show(v)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) == "table" then
    local ok, s = pcall(T.json.encode, v)
    if ok then return s end
  end
  return tostring(v)
end

local function deepEqual(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if not deepEqual(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end
T.deepEqual = deepEqual

function T.eq(actual, expected, msg)
  if not deepEqual(actual, expected) then
    error((msg and (msg .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
  end
end
function T.ok(v, msg)
  if not v then error(msg or "expected a true value", 2) end
  return v
end
function T.no(v, msg)
  if v then error((msg or "expected a false value") .. ": got " .. show(v), 2) end
end
function T.contains(haystack, needle, msg)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    error((msg and (msg .. ": ") or "") .. show(needle) .. " not in " .. show(haystack), 2)
  end
end
function T.raises(fn, pattern)
  local ok, err = pcall(fn)
  if ok then error("expected an error", 2) end
  if pattern and not tostring(err):find(pattern) then error("error " .. show(tostring(err)) .. " does not match " .. pattern, 2) end
end

function T.readFile(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

function T.run()
  local failed = 0
  for _, t in ipairs(tests) do
    local ok, err = xpcall(t.fn, debug.traceback)
    if ok then
      print("ok - " .. t.name)
    else
      failed = failed + 1
      print("not ok - " .. t.name .. "\n" .. tostring(err))
    end
  end
  print(string.format("%d tests, %d failed (%s)", #tests, failed, _VERSION))
  os.exit(failed == 0 and 0 or 1)
end

-- JSON ---------------------------------------------------------------------------------------------------------

local json = {}
T.json = json

local ESCAPE = {['"'] = '\\"', ["\\"] = "\\\\", ["/"] = "\\/", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n",
                ["\r"] = "\\r", ["\t"] = "\\t"}
local function encodeString(s)
  return '"' .. s:gsub('[\0-\31"\\/]', function(c)
    return ESCAPE[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local function isArray(t)
  local n = 0
  for k in pairs(t) do
    if math.type(k) ~= "integer" or k < 1 then return false end
    n = n + 1
  end
  for i = 1, n do if t[i] == nil then return false end end
  return true
end

local function encode(v, indent, depth)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if math.type(v) == "integer" then return tostring(v) end
    if v == math.floor(v) and v > -1e15 and v < 1e15 then return string.format("%.1f", v) end
    return string.format("%.17g", v)
  end
  if t == "string" then return encodeString(v) end
  if t ~= "table" then error("cannot encode a " .. t) end
  local nl = indent and ("\n" .. string.rep("  ", depth + 1)) or ""
  local close = indent and ("\n" .. string.rep("  ", depth)) or ""
  local sep = indent and ": " or ":"
  if next(v) == nil then return "[]" end
  local parts = {}
  if isArray(v) then
    for _, item in ipairs(v) do parts[#parts + 1] = encode(item, indent, depth + 1) end
    return "[" .. nl .. table.concat(parts, "," .. nl) .. close .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  for _, k in ipairs(keys) do
    parts[#parts + 1] = encodeString(k) .. sep .. encode(v[k], indent, depth + 1)
  end
  return "{" .. nl .. table.concat(parts, "," .. nl) .. close .. "}"
end
function json.encode(v, pretty) return encode(v, pretty, 0) end

function json.decode(s)
  local pos = 1
  local function fail(what) error(string.format("JSON: %s at %d", what, pos), 0) end
  local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
  local value
  local function str()
    pos = pos + 1
    local out = {}
    while true do
      local c = s:sub(pos, pos)
      if c == "" then fail("unterminated string") end
      if c == '"' then pos = pos + 1; break end
      if c == "\\" then
        local e = s:sub(pos + 1, pos + 1)
        local map = {['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"}
        if map[e] then
          out[#out + 1] = map[e]; pos = pos + 2
        elseif e == "u" then
          local cp = tonumber(s:sub(pos + 2, pos + 5), 16) or fail("bad \\u")
          pos = pos + 6
          if cp >= 0xD800 and cp <= 0xDBFF and s:sub(pos, pos + 1) == "\\u" then
            local lo = tonumber(s:sub(pos + 2, pos + 5), 16)
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            pos = pos + 6
          end
          out[#out + 1] = utf8.char(cp)
        else
          fail("bad escape")
        end
      else
        local stop = s:find('["\\]', pos) or (#s + 1)
        out[#out + 1] = s:sub(pos, stop - 1)
        pos = stop
      end
    end
    return table.concat(out)
  end
  function value()
    ws()
    local c = s:sub(pos, pos)
    if c == "{" then
      pos = pos + 1
      local t = {}
      ws()
      if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
      while true do
        ws()
        if s:sub(pos, pos) ~= '"' then fail("expected a key") end
        local k = str()
        ws()
        if s:sub(pos, pos) ~= ":" then fail("expected :") end
        pos = pos + 1
        t[k] = value()
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == "}" then return t end
        if d ~= "," then fail("expected , or }") end
      end
    elseif c == "[" then
      pos = pos + 1
      local t, n = {}, 0
      ws()
      if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
      while true do
        n = n + 1
        t[n] = value()
        ws()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == "]" then return t end
        if d ~= "," then fail("expected , or ]") end
      end
    elseif c == '"' then
      return str()
    elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
    else
      local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
      if not num or num == "" then fail("unexpected character") end
      pos = pos + #num
      if num:find("[.eE]") then return tonumber(num) + 0.0 end
      return math.tointeger(tonumber(num))
    end
  end
  local v = value()
  ws()
  if pos <= #s then fail("trailing characters") end
  return v
end

return T
