-- One capture poll (glue), run by the tick every 0.5 s while started and not paused.
--
-- The guarantee: a copy that is marked by the time it has settled is never read or stored. The change count grows when an
-- app clears the pasteboard, NOT when it then adds the text, or a marker after the text: a new count may still be half
-- written, and re-checking the count cannot tell. So a new count is left alone for SETTLE_SECONDS; then the types are
-- checked, the text is read once, and the count and the types are checked again. A copy that changed meanwhile starts
-- over; types that changed meanwhile settle again, and types still empty are looked at again for EMPTY_POLLS polls.
local Capture = {}

Capture.TOO_LARGE_ALERT_SECONDS = 60
Capture.SETTLE_SECONDS = 0.2
Capture.EMPTY_POLLS = 4
Capture.REASONS = {"own-write", "no-metadata", "concealed", "unstable", "no-text", "blank", "too-large", "contains-nul"}

-- deps: {pasteboard, policy, isBlank, history = fn() -> h, saver = fn() -> saver, frontmost = fn() -> {name,
--        bundleID}, log, alert = fn(text), now = fn() -> epoch, onCaptured = fn(clip) | nil, bytes = fn(n) -> text,
--        clock = fn() -> seconds, after = fn(seconds, fn) -> timer, pollSoon = fn() (polls, if capture is still on)}
function Capture.new(deps)
  local c = {lastCount = nil, seen = nil, timer = nil, ownCount = nil, captured = 0, skipped = {}, unavailableReads = 0,
             lastCaptureAt = nil, lastTooLargeAlertAt = nil}
  for _, r in ipairs(Capture.REASONS) do c.skipped[r] = 0 end
  local pb, policy, log = deps.pasteboard, deps.policy, deps.log

  local function skip(reason, detail)
    c.skipped[reason] = (c.skipped[reason] or 0) + 1
    log.d("capture skipped: %s%s", reason, detail or "")
  end

  -- Forgets a copy that is still settling.
  function c:cancelTimer()
    if self.timer then
      pcall(function() self.timer:stop() end)
      self.timer = nil
    end
  end

  function c:cancel()
    self.seen = nil
    self:cancelTimer()
  end

  -- What is on the clipboard now is not ingested: only later copies are.
  function c:baseline()
    self:cancel()
    self.lastCount = pb.changeCount()
  end

  -- The count right after our own write (a pick): that copy is ours, not the user's.
  function c:setOwnCount(count)
    self.ownCount = count
  end

  -- This count needs no other look.
  local function done(count)
    c.lastCount = count
    c:cancel()
  end

  local function unstable(when)
    c:cancel()
    skip("unstable", when)
    return "unstable"
  end

  local function typesKey(types) return table.concat(types or {}, "\n") end

  local function settle()
    c:cancelTimer()
    c.seen.at = deps.clock()
    c.timer = deps.after(Capture.SETTLE_SECONDS, function()
      c.timer = nil
      deps.pollSoon()
    end)
  end

  function c:poll()
    local count = pb.changeCount()
    if count == self.lastCount then return "unchanged" end
    if count == self.ownCount then
      done(count)
      skip("own-write")
      return "own-write"
    end
    if not self.seen or self.seen.count ~= count then
      self:cancel()
      self.seen = {count = count, at = deps.clock(), app = deps.frontmost() or {}, empty = 0,
                   types = typesKey(pb.types())}
      settle()
      return "settling"
    end
    if self.timer and deps.clock() - self.seen.at < Capture.SETTLE_SECONDS then return "settling" end

    local app = self.seen.app
    local types = pb.types()
    -- The app is still writing: the mark may yet follow.
    if typesKey(types) ~= self.seen.types then
      self.seen.types = typesKey(types)
      settle()
      return "settling"
    end
    local ok, reason = policy.beforeRead({own = false, types = types})
    if reason == "no-metadata" and self.seen.empty < Capture.EMPTY_POLLS then
      self.seen.empty = self.seen.empty + 1
      return "settling"
    end
    if not ok then
      done(count)
      skip(reason)
      return reason
    end
    if pb.changeCount() ~= count then return unstable(" (after the types)") end
    local text = pb.readString()
    if pb.changeCount() ~= count then return unstable(" (during the read)") end
    ok, reason = policy.beforeRead({own = false, types = pb.types()})
    done(count)
    if not ok then
      skip(reason, " (after the read)")
      return reason
    end

    ok, reason = policy.afterRead({text = text}, deps.isBlank)
    if not ok then
      if reason == "no-text" and policy.hasText(types) then self.unavailableReads = self.unavailableReads + 1 end
      if reason == "too-large" then
        skip(reason, string.format(" (%d bytes)", #text))
        local t = deps.now()
        if not self.lastTooLargeAlertAt or t - self.lastTooLargeAlertAt >= Capture.TOO_LARGE_ALERT_SECONDS then
          self.lastTooLargeAlertAt = t
          deps.alert(string.format("Not added to the clipboard history: %s (limit %s)",
            deps.bytes(#text), deps.bytes(policy.MAX_CLIP_BYTES)))
        end
      else
        skip(reason)
      end
      return reason
    end

    local clip, how = deps.history():add(text, {app = app.name, bundleID = app.bundleID})
    deps.saver():touch()
    self.captured = self.captured + 1
    self.lastCaptureAt = deps.now()
    local _, newlines = text:gsub("\n", "")
    log.d("captured (%s): %d bytes, %d lines, from %s", how, #text, newlines + 1, tostring(app.name or "unknown app"))
    if deps.onCaptured then deps.onCaptured(clip) end
    return how
  end

  function c:state()
    local skipped = {}
    for k, v in pairs(self.skipped) do skipped[k] = v end
    return {captured = self.captured, skipped = skipped, unavailableReads = self.unavailableReads,
            lastCaptureAt = self.lastCaptureAt}
  end

  return c
end

return Capture
