-- What the picker and the menu show for a clip (pure). Never the full text: rows carry the clip's id, which maps
-- back to the history.
local Rows = {}

Rows.TITLE_MAX_CHARS = 100
Rows.MENU_TITLE_MAX_CHARS = 60

local function asciiBlank(s)
  return not s:find("[^ \t\n\r\v\f]")
end

-- Cuts after max code points (counting UTF-8 lead bytes, so it never splits a sequence or raises on bad bytes).
local function cut(s, max)
  local chars = 0
  for i = 1, #s do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then
      chars = chars + 1
      if chars > max then return s:sub(1, i - 1) .. "…" end
    end
  end
  return s
end

-- The first non-blank line, trimmed, with tabs and other control characters as spaces, cut to max characters.
-- isBlank (optional) also treats Unicode spaces as blank.
function Rows.title(text, max, isBlank)
  max = max or Rows.TITLE_MAX_CHARS
  isBlank = isBlank or asciiBlank
  local line
  local start = 1
  while start <= #text + 1 do
    local stop = text:find("[\r\n]", start) or (#text + 1)
    local candidate = text:sub(start, stop - 1)
    if not isBlank(candidate) then
      line = candidate
      break
    end
    start = stop + 1
  end
  if not line then return "(blank)" end
  -- Work on a bounded prefix: a clip may be one 256 KB line, and rows are rebuilt on every keystroke.
  local first = line:find("[^%s%c]") or 1
  line = line:sub(first, first + max * 4 + 8)
  line = line:gsub("%c", " "):gsub("%s+$", "")
  if line == "" then return "(blank)" end               -- control characters only
  return cut(line, max)
end

function Rows.age(seconds)
  seconds = math.floor(tonumber(seconds) or 0)
  if seconds < 60 then return "just now" end
  if seconds < 3600 then return math.floor(seconds / 60) .. " min ago" end
  if seconds < 86400 then return math.floor(seconds / 3600) .. " h ago" end
  return math.floor(seconds / 86400) .. " d ago"
end

local function lineCount(text)
  local _, newlines = text:gsub("\n", "")
  if text:sub(-1) == "\n" then newlines = newlines - 1 end
  return newlines + 1
end

function Rows.size(text)
  local chars = utf8.len(text) or #text
  local s = chars .. (chars == 1 and " char" or " chars")
  local lines = lineCount(text)
  if lines > 1 then s = s .. " · " .. lines .. " lines" end
  return s
end

function Rows.bytes(n)
  if n < 1024 then return n .. " B" end
  if n < 1024 * 1024 then return string.format("%d KB", math.floor(n / 1024 + 0.5)) end
  return string.format("%.1f MB", n / (1024 * 1024))
end

function Rows.subText(clip, now)
  local app = clip.app or "unknown app"
  return app .. " · " .. Rows.age((now or 0) - (clip.touchedAt or 0)) .. " · " .. Rows.size(clip.text)
end

-- --> {{text = <title>, subText = <app · age · size>, id = <clip id>}...}
function Rows.choices(clips, now, isBlank)
  local out = {}
  for i, clip in ipairs(clips) do
    out[i] = {text = Rows.title(clip.text, Rows.TITLE_MAX_CHARS, isBlank), subText = Rows.subText(clip, now), id = clip.id}
  end
  return out
end

return Rows
