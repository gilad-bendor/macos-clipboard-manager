-- A strict JSON decoder (pure) for the history file.
--
-- Why not hs.json.decode: Hammerspoon bridges every JSON value into Lua one by one, at 25-70 µs each (measured:
-- 1,000 clips of five fields took 570 ms on the main thread), while this decoder skips string runs with one find.
-- It reads exactly what hs.json.write writes and what hs.json.decode reads alike: null is absent, [] and {} are an
-- empty table, integers stay integers and other numbers are floats. It refuses invalid UTF-8 and lone surrogates,
-- so that no text it accepts can fail to be written back. --> value | nil, reason
--
-- Json.shape(t) tells what the decoded table was in the text, which Lua tables lose: "object" or "array", and its
-- member count, nulls included ({"x":null} is a one-member object, [null] a one-member array).
local Json = {}

local shapes = setmetatable({}, {__mode = "k"})

-- --> "object" | "array", members | nil (a table this decoder did not make)
function Json.shape(t)
  local s = shapes[t]
  if s then return s.kind, s.members end
end

Json.MAX_DEPTH = 64   -- the history file nests 3 deep

local ESCAPES = {['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"}

local function decode(s)
  local pos, depth = 1, 0
  local function fail(what) error({json = what .. " at byte " .. pos}, 0) end
  local function skip() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end

  local function hex4(at)
    local h = s:sub(at, at + 3)
    if not h:match("^%x%x%x%x$") then fail("bad \\u escape") end
    return tonumber(h, 16)
  end

  local function str()
    pos = pos + 1
    local parts = {}
    while true do
      local stop = s:find('["\\\0-\31]', pos)       -- DEL (127) is allowed raw, as hs.json writes it
      if not stop then fail("unterminated string") end
      if stop > pos then parts[#parts + 1] = s:sub(pos, stop - 1) end
      local c = s:sub(stop, stop)
      if c == '"' then
        pos = stop + 1
        return table.concat(parts)
      elseif c == "\\" then
        local e = s:sub(stop + 1, stop + 1)
        if ESCAPES[e] then
          parts[#parts + 1] = ESCAPES[e]
          pos = stop + 2
        elseif e == "u" then
          local cp = hex4(stop + 2)
          pos = stop + 6
          if cp >= 0xD800 and cp <= 0xDBFF then
            if s:sub(pos, pos + 1) ~= "\\u" then fail("lone surrogate") end
            local lo = hex4(pos + 2)
            if lo < 0xDC00 or lo > 0xDFFF then fail("lone surrogate") end
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            pos = pos + 6
          elseif cp >= 0xDC00 and cp <= 0xDFFF then
            fail("lone surrogate")
          end
          parts[#parts + 1] = utf8.char(cp)
        else
          pos = stop
          fail("bad escape")
        end
      else
        pos = stop
        fail("control character in a string")
      end
    end
  end

  local value
  -- The JSON grammar exactly: -?(0|[1-9][0-9]*)(.[0-9]+)?([eE][+-]?[0-9]+)?
  local function number()
    local start = pos
    if s:sub(pos, pos) == "-" then pos = pos + 1 end
    local int = s:match("^0", pos) or s:match("^[1-9]%d*", pos)
    if not int then fail("bad number") end
    pos = pos + #int
    local isFloat = false
    if s:sub(pos, pos) == "." then
      local frac = s:match("^%d+", pos + 1)
      if not frac then fail("bad number") end
      pos = pos + 1 + #frac
      isFloat = true
    end
    if s:sub(pos, pos):match("[eE]") then
      local exp = s:match("^[-+]?%d+", pos + 1)
      if not exp then fail("bad number") end
      pos = pos + 1 + #exp
      isFloat = true
    end
    if s:sub(pos, pos):match("[%w.]") then fail("bad number") end
    local text = s:sub(start, pos - 1)
    if isFloat then return tonumber(text) + 0.0 end
    return math.tointeger(tonumber(text)) or (tonumber(text) + 0.0)
  end

  function value()
    skip()
    local c = s:sub(pos, pos)
    if c == "{" or c == "[" then
      depth = depth + 1
      if depth > Json.MAX_DEPTH then fail("too deeply nested") end
    end
    if c == "{" then
      pos = pos + 1
      local t, n = {}, 0
      shapes[t] = {kind = "object", members = 0}
      skip()
      if s:sub(pos, pos) == "}" then
        pos = pos + 1
        depth = depth - 1
        return t
      end
      while true do
        n = n + 1
        skip()
        if s:sub(pos, pos) ~= '"' then fail("expected a key") end
        local k = str()
        skip()
        if s:sub(pos, pos) ~= ":" then fail("expected ':'") end
        pos = pos + 1
        t[k] = value()
        skip()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == "}" then
          depth = depth - 1
          shapes[t].members = n
          return t
        end
        if d ~= "," then fail("expected ',' or '}'") end
      end
    elseif c == "[" then
      pos = pos + 1
      local t, n = {}, 0
      shapes[t] = {kind = "array", members = 0}
      skip()
      if s:sub(pos, pos) == "]" then
        pos = pos + 1
        depth = depth - 1
        return t
      end
      while true do
        n = n + 1
        t[n] = value()
        skip()
        local d = s:sub(pos, pos)
        pos = pos + 1
        if d == "]" then
          depth = depth - 1
          shapes[t].members = n
          return t
        end
        if d ~= "," then fail("expected ',' or ']'") end
      end
    elseif c == '"' then
      return str()
    elseif s:sub(pos, pos + 3) == "true" then
      pos = pos + 4
      return true
    elseif s:sub(pos, pos + 4) == "false" then
      pos = pos + 5
      return false
    elseif s:sub(pos, pos + 3) == "null" then
      pos = pos + 4
      return nil
    elseif c:match("[-%d]") then
      return number()
    end
    fail(c == "" and "unexpected end" or "unexpected character")
  end

  local v = value()
  skip()
  if pos <= #s then fail("trailing characters") end
  return v
end

function Json.decode(s)
  if type(s) ~= "string" then return nil, "not a string" end
  if not utf8.len(s) then return nil, "invalid UTF-8" end
  local ok, v = pcall(decode, s)
  if ok then return v end
  if type(v) == "table" and v.json then return nil, v.json end
  return nil, "undecodable"
end

return Json
