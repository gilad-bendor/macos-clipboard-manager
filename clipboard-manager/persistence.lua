-- The history file (pure; the file system, codec and timers are injected): load with quarantine, and the saver.
--
-- ~/.clipboard-manager/history.json, 0600 in a 0700 folder:
--   {"schema": 1, "savedAt": <epoch>, "savedBy": "<version>", "paused": false, "clips": [<records>]}
-- A save is one atomic replacement (fs.writeJson) onto a file verified rw-------; a file that could not be read,
-- is too large, or comes from newer code is never overwritten (saving is blocked); a corrupt one is renamed aside
-- first. Outcomes are reason codes and counts, never content.
--
-- fs (all synchronous):
--   read(path) -> content | nil, code, isMissing        size(path) -> bytes | nil, code, isMissing
--   mode(path) -> "rw-------" | ... | nil, code, isMissing
--   create600(path) -> ok, code     chmod600(path) -> ok, code     writeJson(path, doc) -> ok, code
--   rename(from, to) -> ok, code    remove(path) -> ok, code       list(dir) -> {names} | nil, code
--   kind(path) -> "file" | "directory" | "link" | ... | nil  (lstat: a symlink is a link)
--   ensureDir700(dir) -> ok, code
local Persistence = {}

Persistence.SCHEMA = 1
Persistence.KEEP_CORRUPT = 3
Persistence.SAVE_DEADLINE_SECONDS = 2
Persistence.SAVE_RETRY_SECONDS = 60
Persistence.MAX_FILE_BYTES = 48 * 1024 * 1024
Persistence.PRIVATE_MODE = "rw-------"
Persistence.HISTORY_NAME = "history.json"

local function isIntegral(n)
  return type(n) == "number" and n == n and n == math.floor(n) and n > -math.huge and n < math.huge
end

-- clips must be [] or {} (both empty), or an array without a null. With the codec's shape (json.lua's Json.shape),
-- the text decides: {"x": null} is a one-member object, [1, null] a two-member array, though Lua sees neither.
-- Without it: an empty table or a dense array (integer keys exactly 1..n).
local function isClipsList(t, shape)
  if type(t) ~= "table" then return false end
  local count = 0
  for k in pairs(t) do
    if math.type(k) ~= "integer" or k < 1 then return false end
    count = count + 1
  end
  for i = 1, count do
    if t[i] == nil then return false end
  end
  if shape then
    local kind, members = shape(t)
    if kind == "object" then return members == 0 end
    if kind == "array" then return members == count end
  end
  return true
end

-- The names of our own copies in the folder, exactly: a near miss is not ours, and is never deleted.
local function isCorruptCopy(name)
  local stamp = name:match("^history%.json%.corrupt%-(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)$")
  if stamp then return stamp, 1 end
  local n
  stamp, n = name:match("^history%.json%.corrupt%-(%d%d%d%d%d%d%d%d%-%d%d%d%d%d%d)%-(%d+)$")
  if stamp then return stamp, tonumber(n) end
end
-- Foundation's temporary file of an interrupted atomic write: <target>.sb-<hex>-<random> on current macOS,
-- .dat.nosync<hex>.<random> on older ones.
local function isFoundationTemp(name)
  return name:match("^history%.json%.sb%-[0-9a-f]+%-[A-Za-z0-9]+$") ~= nil
      or name:match("^%.dat%.nosync[0-9a-f]+%.[A-Za-z0-9]+$") ~= nil
end
Persistence.isCorruptCopy = isCorruptCopy
Persistence.isFoundationTemp = isFoundationTemp

-- The corrupt copies beside the file: history.json.corrupt-YYYYMMDD-HHMMSS[-n], sorted oldest first.
local function corruptCopies(names)
  local found = {}
  for _, name in ipairs(names) do
    local stamp, n = isCorruptCopy(name)
    if stamp then found[#found + 1] = {name = name, stamp = stamp, n = n} end
  end
  table.sort(found, function(a, b)
    if a.stamp ~= b.stamp then return a.stamp < b.stamp end
    return a.n < b.n
  end)
  return found
end

local function dirOf(path) return path:match("^(.*)/[^/]*$") or "." end
local function baseOf(path) return path:match("([^/]*)$") end

-- Renames a corrupt file aside and keeps the newest KEEP_CORRUPT copies. --> newName | nil, code
local function quarantine(path, deps)
  local fs = deps.fs
  local stamp = deps.stamp()
  local target = path .. ".corrupt-" .. stamp
  local n = 1
  while fs.size(target) ~= nil do
    n = n + 1
    if n > 1000 then return nil, "quarantine-name" end
    target = path .. ".corrupt-" .. stamp .. "-" .. n
  end
  local ok, code = fs.rename(path, target)
  if not ok then return nil, code or "quarantine-failed" end
  local names = fs.list(dirOf(path))
  if names then
    local copies = corruptCopies(names)
    for i = 1, #copies - Persistence.KEEP_CORRUPT do
      local old = dirOf(path) .. "/" .. copies[i].name
      if fs.kind(old) == "file" then fs.remove(old) end
    end
  end
  return baseOf(target)
end

-- deps: {fs, codec = {decode, shape (optional)}, stamp = fn() -> "YYYYMMDD-HHMMSS"}
-- --> {records = {...}, paused = bool, blocked = nil | code, notice = nil | code, quarantinedAs = nil | name,
--      savedBy = nil | string}
-- blocked codes: unreadable, too-large, newer-schema, quarantine-failed. notice codes: missing, unreadable,
-- too-large, newer-schema, quarantined, quarantine-failed.
function Persistence.load(path, deps)
  local fs = deps.fs
  local result = {records = {}, paused = false}
  local size, sizeCode, sizeMissing = fs.size(path)
  if size == nil then
    if sizeMissing then
      result.notice = "missing"
    else
      result.blocked, result.notice = "unreadable", "unreadable"
      result.code = sizeCode
    end
    return result
  end
  if size == 0 then                                      -- created, then its first write failed: nothing to keep
    result.notice = "missing"
    return result
  end
  if size > Persistence.MAX_FILE_BYTES then
    result.blocked, result.notice = "too-large", "too-large"
    return result
  end
  local content, readCode, readMissing = fs.read(path)
  if content == nil then
    if readMissing then
      result.notice = "missing"
    else
      result.blocked, result.notice, result.code = "unreadable", "unreadable", readCode
    end
    return result
  end

  local doc = deps.codec.decode(content)
  local corrupt
  if type(doc) ~= "table" then
    corrupt = "undecodable"
  elseif isIntegral(doc.schema) and doc.schema > Persistence.SCHEMA then
    result.blocked, result.notice = "newer-schema", "newer-schema"
    return result
  elseif doc.schema ~= Persistence.SCHEMA then
    corrupt = "schema"
  elseif not isClipsList(doc.clips, deps.codec.shape) then
    corrupt = "clips"
  elseif doc.paused ~= nil and type(doc.paused) ~= "boolean" then
    corrupt = "paused"
  end
  if corrupt then
    result.corrupt = corrupt
    local name, code = quarantine(path, deps)
    if name then
      result.notice, result.quarantinedAs = "quarantined", name
    else
      result.blocked, result.notice, result.code = "quarantine-failed", "quarantine-failed", code
    end
    return result
  end
  result.records = doc.clips
  result.paused = doc.paused == true
  result.savedBy = type(doc.savedBy) == "string" and doc.savedBy or nil
  return result
end

-- deps: {fs, timer = {after = fn(seconds, fn) -> handle with :stop()}, now = fn() -> epoch, clock = fn() -> seconds,
--        onResult = fn(result) (optional: the outcome of a deadline flush)}
-- buildDocument() -> the document to write.
function Persistence.newSaver(path, deps, buildDocument)
  local fs = deps.fs
  local saver = {dirty = false, blockedCode = nil, timer = nil, retrying = false, lastSavedAt = nil, lastError = nil, lastSaveMs = nil}

  local function cancelTimer()
    if saver.timer then
      pcall(function() saver.timer:stop() end)
      saver.timer = nil
    end
  end

  -- Makes sure the target exists and is rw-------. --> ok
  local function ensurePrivate()
    local mode, _, missing = fs.mode(path)
    if mode == nil then
      if not missing then return false end
      if deps.ensureDir then deps.ensureDir() end
      if not fs.create600(path) then return false end
      mode = fs.mode(path)
    end
    if mode ~= Persistence.PRIVATE_MODE then
      fs.chmod600(path)
      mode = fs.mode(path)
    end
    return mode == Persistence.PRIVATE_MODE
  end

  local function arm(seconds, retrying)
    cancelTimer()
    saver.retrying = retrying
    saver.timer = deps.timer.after(seconds, function()
      saver.timer = nil
      local result = saver:flush()
      if deps.onResult then deps.onResult(result) end
    end)
  end

  -- A save that failed is tried again later, without waiting for the next change.
  local function failed(result)
    arm(Persistence.SAVE_RETRY_SECONDS, true)
    return result
  end

  -- Marks the history changed. Arms ONE timer if none is armed: a deadline, not a trailing debounce, so the oldest
  -- unsaved change is at most SAVE_DEADLINE_SECONDS old.
  function saver:touch()
    self.dirty = true
    if not self.timer or self.retrying then arm(Persistence.SAVE_DEADLINE_SECONDS, false) end
  end

  -- --> "saved" | "clean" | "blocked:<code>" | "failed:<code>"
  function saver:flush()
    cancelTimer()
    if self.blockedCode then return "blocked:" .. self.blockedCode end
    if not self.dirty then return "clean" end
    local started = deps.clock and deps.clock()
    if not ensurePrivate() then
      self.lastError = "mode"
      return failed("blocked:mode")
    end
    local okBuild, doc = pcall(buildDocument)
    if not okBuild then
      self.lastError = "document"
      return failed("failed:document")
    end
    local ok, code = fs.writeJson(path, doc)
    if not ok then
      self.lastError = code or "write"
      return failed("failed:" .. self.lastError)
    end
    if fs.mode(path) ~= Persistence.PRIVATE_MODE then
      fs.chmod600(path)
      if fs.mode(path) ~= Persistence.PRIVATE_MODE then
        self.lastError = "mode"
        return failed("failed:mode")
      end
    end
    self.dirty = false
    self.lastError = nil
    self.lastSavedAt = deps.now()
    if started then self.lastSaveMs = math.floor((deps.clock() - started) * 1000 + 0.5) end
    return "saved"
  end

  -- Blocks saving for good (this Lua state): the file on disk must not be overwritten.
  function saver:block(code)
    self.blockedCode = code
    cancelTimer()
  end

  function saver:state()
    return {dirty = self.dirty, blocked = self.blockedCode, lastSavedAt = self.lastSavedAt,
            lastError = self.lastError, lastSaveMs = self.lastSaveMs}
  end

  return saver
end

-- Files known to hold no clips: the settings, the logs, Finder's own.
local function holdsNoClips(name)
  return name == "config.json" or name == "clipboard-manager.log" or name == "clipboard-manager.log.1"
      or name == ".DS_Store"
end

-- After a Clear: removes the copies that may hold clips (the corrupt copies and Foundation's temporaries: regular
-- files whose names match exactly), then lists the folder again.
-- --> {removed = {names}, failed = {names}, leftovers = {names}} (leftovers: anything that may still hold clips:
--     failed removals and every name it cannot account for; history.json itself is the caller's to judge)
function Persistence.purgeCopies(dir, fs)
  local result = {removed = {}, failed = {}, leftovers = {}}
  local names, code = fs.list(dir)
  if not names then
    result.listError = code or "list"
    return result
  end
  for _, name in ipairs(names) do
    if (isCorruptCopy(name) or isFoundationTemp(name)) and fs.kind(dir .. "/" .. name) == "file" then
      local ok = fs.remove(dir .. "/" .. name)
      local list = ok and result.removed or result.failed
      list[#list + 1] = name
    end
  end
  names, code = fs.list(dir)
  if not names then
    result.listError = code or "list"
    return result
  end
  for _, name in ipairs(names) do
    if name ~= Persistence.HISTORY_NAME and not holdsNoClips(name) then
      result.leftovers[#result.leftovers + 1] = name
    end
  end
  table.sort(result.leftovers)
  return result
end

return Persistence
