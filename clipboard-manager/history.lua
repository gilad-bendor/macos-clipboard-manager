-- The clipboard history in memory (pure): an LRU list with dedupe, a size budget and search.
--
-- Clips are most recent first. Re-adding a text moves its clip to the top (dedupe by exact bytes). The budget
-- counts each clip's serialized size (storedSize), so the history file stays under MAX_TOTAL_BYTES; lowering the
-- count or the budget drops the oldest. Folded text (for case-insensitive search) is computed once per clip.
--
-- clip: {id, text, folded, app, bundleID, addedAt, touchedAt, size}
local History = {}

History.MAX_TOTAL_BYTES = 16 * 1024 * 1024
History.ENVELOPE_RESERVE = 256      -- the document around the clips: schema, savedAt, savedBy, paused, brackets
History.META_MAX_BYTES = 256        -- app / bundleID longer than this are dropped
History.RECORD_OVERHEAD = 96        -- field names, quotes, separators and two 10-digit times
History.MAX_TIME = 4102444800       -- 2100-01-01: times are integers in [0, MAX_TIME]
History.DEFAULT_MAX = 200

local methods = {}
local mt = {__index = methods}

-- The JSON-escaped length of s, as Hammerspoon's encoder writes it: non-ASCII raw, `"` `\` `/` and \b \f \n \r \t
-- as two bytes, other bytes below 0x20 as \u00XX.
local function escapedLength(s)
  if s == nil then return 0 end
  local _, twoByte = s:gsub('["\\/\b\f\n\r\t]', "")
  local _, controls = s:gsub("[\0-\31]", "")
  local _, shortControls = s:gsub("[\b\f\n\r\t]", "")
  return #s + twoByte + 5 * (controls - shortControls)
end

-- An upper bound of the clip's size in the history file (bytes).
function History.storedSize(clip)
  return escapedLength(clip.text) + escapedLength(clip.app) + escapedLength(clip.bundleID) + History.RECORD_OVERHEAD
end

function History.clampTime(t, fallback)
  if type(t) ~= "number" or t ~= t then return fallback end
  t = math.floor(t)
  if t < 0 then return 0 end
  if t > History.MAX_TIME then return History.MAX_TIME end
  return math.tointeger(t) or fallback
end

-- A NUL is never kept: Hammerspoon's JSON writer would change it (capture_policy.lua).
local function metaString(v)
  if type(v) == "string" and #v > 0 and #v <= History.META_MAX_BYTES and not v:find("\0", 1, true) then return v end
  return nil
end

-- opts: {max = 200, maxTotalBytes = MAX_TOTAL_BYTES, now = os.time, fold = string.lower}
function History.new(opts)
  opts = opts or {}
  return setmetatable({
    order = {},          -- ids, most recent first
    byId = {},
    byText = {},
    nextId = 1,
    max = opts.max or History.DEFAULT_MAX,
    maxTotalBytes = opts.maxTotalBytes or History.MAX_TOTAL_BYTES,
    bytes = 0,
    budgetEvictions = 0,
    nowFn = opts.now or os.time,
    fold = opts.fold or string.lower,
  }, mt)
end

local function now(h)
  return History.clampTime(h.nowFn(), 0)
end

local function indexOf(h, id)
  for i, v in ipairs(h.order) do
    if v == id then return i end
  end
end

local function unlink(h, index)
  local id = table.remove(h.order, index)
  local clip = h.byId[id]
  h.byId[id] = nil
  h.byText[clip.text] = nil
  h.bytes = h.bytes - clip.size
  return clip
end

local function newClip(h, text, app, bundleID, addedAt, touchedAt)
  local clip = {id = h.nextId, text = text, folded = h.fold(text), app = app, bundleID = bundleID,
                addedAt = addedAt, touchedAt = touchedAt}
  clip.size = History.storedSize(clip)
  h.nextId = h.nextId + 1
  return clip
end

local function link(h, clip, index)
  table.insert(h.order, index or 1, clip.id)
  h.byId[clip.id] = clip
  h.byText[clip.text] = clip
  h.bytes = h.bytes + clip.size
end

function methods:budget()
  return self.maxTotalBytes - History.ENVELOPE_RESERVE
end

-- Drops the oldest clips over the count, then over the budget (never the newest one). --> dropped, oldest first
local function trim(h, countBudgetEvictions)
  local dropped = {}
  while #h.order > h.max do dropped[#dropped + 1] = unlink(h, #h.order) end
  while h.bytes > h:budget() and #h.order > 1 do
    dropped[#dropped + 1] = unlink(h, #h.order)
    if countBudgetEvictions then h.budgetEvictions = h.budgetEvictions + 1 end
  end
  return dropped
end

-- --> clip, "added" | "moved", evicted (oldest first). meta {app, bundleID} replaces a re-copied clip's source.
function methods:add(text, meta)
  local t = now(self)
  local clip = self.byText[text]
  if clip then
    unlink(self, indexOf(self, clip.id))
    clip.touchedAt = t
    if meta then
      clip.app, clip.bundleID = metaString(meta.app), metaString(meta.bundleID)
      clip.size = History.storedSize(clip)
    end
    link(self, clip, 1)
    return clip, "moved", trim(self, true)
  end
  meta = meta or {}
  clip = newClip(self, text, metaString(meta.app), metaString(meta.bundleID), t, t)
  link(self, clip, 1)
  return clip, "added", trim(self, true)
end

-- A pick: moves the clip to the top. --> clip | nil
function methods:touch(id)
  local index = indexOf(self, id)
  if not index then return nil end
  local clip = unlink(self, index)
  clip.touchedAt = now(self)
  link(self, clip, 1)
  return clip
end

function methods:remove(id)
  local index = indexOf(self, id)
  if not index then return false end
  unlink(self, index)
  return true
end

function methods:clear()
  local n = #self.order
  self.order, self.byId, self.byText, self.bytes = {}, {}, {}, 0
  return n
end

-- --> the clips dropped by a lower count, oldest first
function methods:setMax(n)
  self.max = n
  return trim(self, false)
end

function methods:get(id) return self.byId[id] end
function methods:count() return #self.order end
function methods:totalBytes() return self.bytes end
function methods:evictedByBudget() return self.budgetEvictions end

function methods:list(limit)
  local out = {}
  for i, id in ipairs(self.order) do
    if limit and i > limit then break end
    out[i] = self.byId[id]
  end
  return out
end

-- The clips whose folded text contains the folded query (a plain substring, anywhere in the whole text).
-- An empty query is list(limit).
function methods:search(query, limit)
  if query == nil or query == "" then return self:list(limit) end
  local needle = self.fold(query)
  local out = {}
  for _, id in ipairs(self.order) do
    local clip = self.byId[id]
    if clip.folded:find(needle, 1, true) then
      out[#out + 1] = clip
      if limit and #out >= limit then break end
    end
  end
  return out
end

function methods:toRecords()
  local out = {}
  for i, id in ipairs(self.order) do
    local c = self.byId[id]
    out[i] = {text = c.text, app = c.app, bundleID = c.bundleID, addedAt = c.addedAt, touchedAt = c.touchedAt}
  end
  return out
end

-- Rebuilds a history from the file's records, most recent first. Invalid records (text not a non-blank string
-- within maxClipBytes), texts with a NUL, and later duplicates are dropped; times are clamped (any other value becomes now); app or
-- bundleID that is not a string within META_MAX_BYTES becomes absent. Then the count and the budget are applied.
-- opts: History.new's, plus isBlank (fn) and maxClipBytes.
-- --> h, problems {invalid, nul, duplicate, trimmed, metaDropped, timesFixed, changed = bool}
function History.fromRecords(records, opts)
  local h = History.new(opts)
  local t = now(h)
  local isBlank = opts.isBlank or function(s) return not s:find("%S") end
  local maxClipBytes = opts.maxClipBytes or math.huge
  local p = {invalid = 0, duplicate = 0, trimmed = 0, metaDropped = 0, timesFixed = 0, nul = 0}
  for _, r in ipairs(type(records) == "table" and records or {}) do
    local text = type(r) == "table" and r.text or nil
    if type(text) ~= "string" or text == "" or #text > maxClipBytes or isBlank(text) then
      p.invalid = p.invalid + 1
    elseif text:find("\0", 1, true) then
      p.nul = p.nul + 1
    elseif h.byText[text] then
      p.duplicate = p.duplicate + 1
    else
      local app, bundleID = metaString(r.app), metaString(r.bundleID)
      if (r.app ~= nil and app == nil) or (r.bundleID ~= nil and bundleID == nil) then p.metaDropped = p.metaDropped + 1 end
      local addedAt, touchedAt = History.clampTime(r.addedAt, t), History.clampTime(r.touchedAt, t)
      if addedAt ~= r.addedAt or touchedAt ~= r.touchedAt then p.timesFixed = p.timesFixed + 1 end
      link(h, newClip(h, text, app, bundleID, addedAt, touchedAt), #h.order + 1)
    end
  end
  p.trimmed = #trim(h, false)
  p.changed = (p.invalid + p.nul + p.duplicate + p.trimmed + p.metaDropped + p.timesFixed) > 0
  return h, p
end

return History
