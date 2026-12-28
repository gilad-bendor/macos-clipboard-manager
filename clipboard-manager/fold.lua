-- Case folding for search, and the blank test (pure).
--
-- Fold.new(data) takes the table casefold_data.lua returns (Unicode default full case folding for code points
-- >= 0x80) and gives {fold = fn(s), isBlank = fn(s)}. ASCII goes through string.lower, which only touches A-Z in the
-- C locale Hammerspoon runs in. Every code point folds independently, so one gsub pass is exact; a malformed UTF-8
-- sequence matches no key and stays as it is (never an error).
local Fold = {}

-- Beside ASCII whitespace, these code points count as blank (U+0085, U+00A0, U+1680, U+2000-U+200B, U+2028,
-- U+2029, U+202F, U+205F, U+3000, U+FEFF), as UTF-8 sequences.
local BLANK = {
  ["\194\133"] = true, ["\194\160"] = true, ["\225\154\128"] = true,
  ["\226\128\168"] = true, ["\226\128\169"] = true, ["\226\128\175"] = true, ["\226\129\159"] = true,
  ["\227\128\128"] = true, ["\239\187\191"] = true,
}
for cp = 0x2000, 0x200B do BLANK[utf8.char(cp)] = true end
Fold.BLANK_SEQUENCES = BLANK

local ASCII_SPACE = "[ \t\n\r\v\f]"
local NOT_ASCII_SPACE = "[^ \t\n\r\v\f]"

function Fold.isBlank(s)
  if not s:find(NOT_ASCII_SPACE) then return true end
  -- Any byte that is neither ASCII whitespace nor part of a multi-byte sequence is visible.
  if s:find("[^ \t\n\r\v\f\128-\255]") then return false end
  local rest = s:gsub("[\192-\247][\128-\191]*", function(seq)
    if BLANK[seq] then return "" end
  end)
  return not rest:gsub(ASCII_SPACE, ""):find(".")
end

function Fold.new(data)
  assert(type(data) == "table", "Fold.new needs the case folding table")
  local function fold(s)
    local lowered = s:lower()
    if not lowered:find("[\128-\255]") then return lowered end
    return (lowered:gsub("[\192-\247][\128-\191]+", data))
  end
  return {fold = fold, isBlank = Fold.isBlank}
end

return Fold
