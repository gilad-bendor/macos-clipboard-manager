-- The logger (sinks injected): the Hammerspoon console (an hs.logger) and a rotating file.
--
-- Lines are "YYYY-MM-DD HH:MM:SS [I] message", appended to clipboard-manager.log and rotated to .log.1 at
-- MAX_FILE_BYTES, both 0600. It never creates the folder: while the folder is missing, the file sink drops lines.
-- Callers never pass a clip's text or its first line: lengths, line counts, the source app, codes and durations.
local Log = {}

Log.MAX_FILE_BYTES = 512 * 1024
Log.RECENT_LINES = 50
Log.RETRY_SECONDS = 60
Log.LEVELS = {error = 1, warning = 2, info = 3, debug = 4}
local LETTER = {"E", "W", "I", "D"}
local SINK_METHOD = {"e", "w", "i", "d"}

-- opts: {level = "info", file = path | nil, fs = {append = fn(path, text) -> ok, size = fn(path) -> n | nil,
--        rename = fn(from, to) -> ok, mode, create600, chmod600 (optional: persistence.lua's)},
--        sink = hs.logger instance | nil, date = os.date, now = os.time}
function Log.new(opts)
  local log = {}
  local level = Log.LEVELS[opts.level] or Log.LEVELS.info
  local recent = {}
  local fileSize = nil
  local date = opts.date or os.date
  local fs, file, sink = opts.fs, opts.file, opts.sink

  local function format(fmt, ...)
    local ok, s = pcall(string.format, fmt, ...)
    if ok then return s end
    local parts = {tostring(fmt)}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    return table.concat(parts, " ")
  end

  -- The log is private (0600) like the history, though it holds no clip. Lines are appended only to a file verified
  -- rw-------; when that cannot be had, they go to the console and recent() only, fileProblem() says so, and the file
  -- is tried again RETRY_SECONDS later. Appending never creates the file (create600 does).
  local now = opts.now or os.time
  local fileProblem, retryAt = nil, nil

  -- --> true when path is a file rw------- (made so if needed), or absent and not to be created.
  local function private(path, create)
    if not (fs.mode and fs.chmod600) then return true end
    local mode, _, missing = fs.mode(path)
    if mode == nil then
      if not missing then return false end
      if not create then return true end
      if not (fs.create600 and fs.create600(path)) then return false end
      mode = fs.mode(path)
    end
    if mode ~= "rw-------" then
      fs.chmod600(path)
      mode = fs.mode(path)
    end
    return mode == "rw-------"
  end

  -- Every write checks the file is still rw------- (one stat): a replaced or widened file is fixed, or not written.
  local function ready()
    if fileSize ~= nil and (not fs.mode or fs.mode(file) == "rw-------") then return true end
    fileSize = nil
    if retryAt and now() < retryAt then return false end
    local dir = file:match("^(.*)/[^/]+$")
    if fs.mode and dir and fs.mode(dir) ~= "directory" then return false end   -- no folder yet: drop, silently
    if private(file, true) and private(file .. ".1", false) then
      fileProblem, retryAt = nil, nil
      fileSize = fs.size(file) or 0
      return true
    end
    fileProblem = "the log file could not be made private (0600): logging to the console only"
    retryAt = now() + Log.RETRY_SECONDS
    return false
  end

  local function toFile(line)
    if not (fs and file) then return end
    if not ready() then return end
    if fileSize + #line > Log.MAX_FILE_BYTES then
      if not fs.rename(file, file .. ".1") then
        fileSize = nil
        fileProblem = "the log could not be rotated: logging to the console only"
        retryAt = now() + Log.RETRY_SECONDS
        return
      end
      fileSize = nil
      if not ready() then return end
    end
    if fs.append(file, line) then
      fileSize = fileSize + #line
    else
      fileSize = nil
    end
  end

  local function write(n, fmt, ...)
    if n > level then return end
    local message = format(fmt, ...)
    local line = date("%Y-%m-%d %H:%M:%S") .. " [" .. LETTER[n] .. "] " .. message
    recent[#recent + 1] = line
    if #recent > Log.RECENT_LINES then table.remove(recent, 1) end
    if sink then pcall(sink[SINK_METHOD[n]], message) end
    pcall(toFile, line .. "\n")
  end

  function log.e(fmt, ...) write(1, fmt, ...) end
  function log.w(fmt, ...) write(2, fmt, ...) end
  function log.i(fmt, ...) write(3, fmt, ...) end
  function log.d(fmt, ...) write(4, fmt, ...) end

  function log.setLevel(name)
    if not Log.LEVELS[name] then return false end
    level = Log.LEVELS[name]
    if sink and sink.setLogLevel then pcall(sink.setLogLevel, name) end
    return true
  end

  function log.level()
    for name, n in pairs(Log.LEVELS) do
      if n == level then return name end
    end
  end

  function log.fileProblem() return fileProblem end

  function log.recent()
    return {table.unpack(recent)}
  end

  log.file = file
  log.setLevel(opts.level or "info")
  return log
end

return Log
