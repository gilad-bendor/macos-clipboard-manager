-- The two shortcuts (glue): "copy" (keyboardShortcut) and "paste" (pasteKeyboardShortcut) open the picker; each is a
-- chord (hotkey.lua, one per action) or a double tap of a modifier key (one event tap for both, doubletap.lua).
--
-- The event tap listens to flagsChanged only, never keyDown or keyUp: it sees modifier keys, never typing. It
-- exists only while a double tap is configured, never consumes an event, and fires its action asynchronously
-- (a 0-s timer), never inside the tap's callback. macOS disables a tap that times out or on some user input:
-- check() re-enables it (from the module's 2-s tick) and counts it.
--
-- Under secure input (some process, e.g. loginwindow, holds it), macOS withholds chords whose only modifiers are
-- ⌥ (and ⇧): check() names that as a problem, with the holder's name. Double taps keep working.
local Shortcuts = {}

Shortcuts.ACTIONS = {"copy", "paste"}
Shortcuts.SETTING = {copy = "keyboardShortcut", paste = "pasteKeyboardShortcut"}
Shortcuts.HOLDER_RECHECK_SECONDS = 60
Shortcuts.TAP_RETRY_SECONDS = 10

-- deps: {hs, platform, log, alert, Shortcut, Hotkey, DoubleTap, onAction = fn("copy" | "paste")}
function Shortcuts.new(deps)
  local hs, P, log, Shortcut, DoubleTap = deps.hs, deps.platform, deps.log, deps.Shortcut, deps.DoubleTap
  -- gen: the shortcuts' generation. A deferred fire captures it, and any effective change of the shortcuts (or a gap
  -- in what the tap observed) bumps it, so a gesture or a queued fire never crosses a rebind.
  local sc = {parsed = {}, hotkeys = {}, targets = {}, targetsKey = "", tap = nil, tapError = nil, reEnables = 0,
              lastTapAttempt = nil, pending = nil, gen = 0, accessibility = nil, secure = {}, securePeriod = 0,
              logged = {}}

  local function logOnce(key, fmt, ...)
    if sc.logged[key] then return end
    sc.logged[key] = true
    log.w(fmt, ...)
  end

  for _, action in ipairs(Shortcuts.ACTIONS) do
    sc.hotkeys[action] = deps.Hotkey.new({hs = hs, log = log, parse = Shortcut.parse, alert = deps.alert,
                                          onPress = function() deps.onAction(action) end})
  end

  local detector

  local function cancelPending()
    local pending = sc.pending
    sc.pending = nil
    if pending then pcall(function() pending:stop() end) end
  end

  -- Forgets a half gesture and any queued fire.
  local function invalidate()
    sc.gen = sc.gen + 1
    cancelPending()
    if detector then detector:reset() end
  end

  detector = DoubleTap.newDetector({onFire = function(kc)
    local action = sc.targets[kc]
    if not action then return end
    cancelPending()
    local gen = sc.gen
    sc.pending = P.timer.after(0, function()
      sc.pending = nil
      if gen == sc.gen and sc.targets[kc] == action then deps.onAction(action) end
    end)
  end})
  sc.detector = detector

  local function tapEnabled(tap)
    if not tap then return false end
    local ok, enabled = pcall(function() return tap:isEnabled() end)
    return ok and enabled == true
  end

  local function onEvent(e)
    -- When the key moved, not when the event arrived: a busy main thread delivers slow presses in one burst.
    local ok, err = pcall(function()
      local now, at = P.clock(), e:timestamp() / 1e9
      if math.abs(now - at) > 5 then at = now end        -- 0 for a synthetic event; or not on this clock
      detector:event(e:getKeyCode(), e:getFlags(), at)
    end)
    if not ok then logOnce("event|" .. tostring(err), "double-tap event failed: %s", tostring(err)) end
    return false
  end

  -- Hammerspoon's start returns the tap even when macOS refused to create it: only isEnabled() tells.
  local function startTap()
    sc.lastTapAttempt = P.now()
    if not sc.tap then
      local ok, tapOrErr = pcall(function()
        local tap = hs.eventtap.new({hs.eventtap.event.types.flagsChanged}, onEvent)
        if not tap then error("hs.eventtap.new returned nothing") end
        return tap
      end)
      if not ok then
        sc.tapError = tostring(tapOrErr):match("^[^\n]*")
        logOnce("tap|" .. sc.tapError, "the double-tap key watcher could not be created: %s", sc.tapError)
        return false
      end
      sc.tap = tapOrErr
    end
    local tap = sc.tap
    pcall(function() tap:start() end)
    if tapEnabled(tap) then
      sc.tapError, sc.tapWasUp, sc.lastTapAttempt = nil, true, nil   -- the backoff is for failures only
      return true
    end
    sc.tapError = "macOS did not start it"
    logOnce("tap-disabled", "the double-tap key watcher did not start (is Hammerspoon trusted for Accessibility?)")
    return false
  end

  local function stopTap()
    local tap = sc.tap
    sc.tap, sc.tapError, sc.tapWasUp = nil, nil, nil
    if tap then pcall(function() tap:stop() end) end
    detector:reset()
  end

  -- Both actions' effective bindings, chords and double taps: any change drops a half gesture and a queued fire.
  local function bindingsKey(wanted, targets)
    local keys = {}
    for kc, action in pairs(targets) do keys[#keys + 1] = kc .. "=" .. action end
    table.sort(keys)
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local parsed = wanted[action]
      keys[#keys + 1] = action .. ":" .. (parsed and parsed.kind == "chord" and parsed.canonical or "-")
    end
    return table.concat(keys, ",")
  end

  -- values: settings.lua's (keyboardShortcut, pasteKeyboardShortcut; absent = unbound). Both actions are reconciled
  -- together: a chord the other action is to take is released first (a swap, or both converging on one chord), then
  -- copy is bound before paste. A failed rebind keeps its previous chord only when no other action now wants it.
  function sc:apply(values)
    local wanted, targets = {}, {}
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local spec = values[Shortcuts.SETTING[action]]
      local parsed = spec and Shortcut.parse(spec) or nil
      wanted[action] = parsed
      if parsed and parsed.kind == "double" then
        for _, kc in ipairs(DoubleTap.keycodesFor(parsed)) do targets[kc] = targets[kc] or action end
      end
    end
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local current = self.hotkeys[action].current
      for _, other in ipairs(Shortcuts.ACTIONS) do
        local otherWants = wanted[other]
        if other ~= action and current and otherWants and otherWants.canonical == current.canonical then
          self.hotkeys[action]:delete()
        end
      end
    end
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local parsed = wanted[action]
      self.parsed[action] = parsed
      self.hotkeys[action]:apply(parsed and parsed.kind == "chord" and parsed.canonical or nil)
    end
    local key = bindingsKey(wanted, targets)
    if key ~= self.targetsKey then invalidate() end
    self.targets, self.targetsKey = targets, key
    if not next(targets) then stopTap() end
    self:check()                                         -- check() owns every tap start (trust, backoff)
  end

  -- The watchdog (every 2 s while started): restarts a tap macOS disabled (not while Hammerspoon is untrusted, and
  -- at most every TAP_RETRY_SECONDS), counting only restarts that took; a gap in what the tap saw drops any half
  -- gesture. Then it refreshes Accessibility and the secure-input state.
  function sc:check()
    if next(self.targets) then
      self.accessibility = P.accessibility()
      if not tapEnabled(self.tap) then
        local wasRunning = self.tap ~= nil and not self.tapError
        if wasRunning then
          invalidate()                                   -- a gap in what it saw
          self.tapError = "disabled by macOS"
        end
        local due = not self.lastTapAttempt or P.now() - self.lastTapAttempt >= Shortcuts.TAP_RETRY_SECONDS
        local recovering = self.tapWasUp
        if self.accessibility and (due or wasRunning) and startTap() and recovering then
          self.reEnables = self.reEnables + 1
          log.i("the double-tap key watcher was disabled by macOS: re-enabled (%d)", self.reEnables)
        end
      end
    else
      self.accessibility = nil
    end
    local ok, err = pcall(function() self:checkSecureInput() end)
    if not ok then logOnce("secure|" .. tostring(err), "the secure-input check failed: %s", tostring(err)) end
  end

  -- Only while an ⌥-only chord is set. The holder is looked up once per on-period (and at most once a minute), one
  -- lookup at a time; a result from an earlier on-period is ignored, and "a process" is named while it is pending.
  function sc:checkSecureInput()
    local watched = false
    for _, action in ipairs(Shortcuts.ACTIONS) do
      if Shortcut.isOptionOnly(self.parsed[action]) then watched = true end
    end
    if not watched then
      self.secure = {}
      return
    end
    local secure = self.secure
    if not P.secureInputEnabled() then
      if secure.on then self.securePeriod = self.securePeriod + 1 end
      self.secure = {on = false}
      return
    end
    if not secure.on then
      self.securePeriod = self.securePeriod + 1
      secure = {on = true}
      self.secure = secure
    end
    local now = P.now()
    -- One lookup in flight at a time, across on-periods: a new period waits for the old task to end.
    if self.holderInFlight or (secure.checkedAt and now - secure.checkedAt < Shortcuts.HOLDER_RECHECK_SECONDS) then
      return
    end
    secure.checkedAt, self.holderInFlight = now, true
    local period = self.securePeriod
    P.secureInputHolder(function(name)
      sc.holderInFlight = false
      if period == sc.securePeriod and sc.secure == secure then secure.holder = name or "an unknown process" end
    end)
  end

  function sc:delete()
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local hk = self.hotkeys[action]
      pcall(function() hk:delete() end)
    end
    invalidate()
    stopTap()
    self.targets, self.targetsKey, self.parsed, self.secure = {}, "", {}, {}
    self.securePeriod = self.securePeriod + 1
  end

  local function tapRunning() return tapEnabled(sc.tap) end

  -- --> {canonical, display, kind = "chord" | "double" | nil, bound, active, error}
  function sc:actionState(action)
    local parsed = self.parsed[action]
    if not parsed then return {bound = false, active = false} end
    if parsed.kind == "chord" then
      local st = self.hotkeys[action]:state(parsed.canonical)
      st.kind = "chord"
      if st.bound and self.secure.on and Shortcut.isOptionOnly(parsed) then st.active = false end
      return st
    end
    local bound = tapRunning()
    return {canonical = parsed.canonical, display = parsed.display, kind = "double", bound = bound,
            active = bound and tapRunning() and self.accessibility ~= false, error = self.tapError}
  end

  function sc:state()
    local tap = {running = self.tap ~= nil, enabled = tapRunning(), reEnables = self.reEnables,
                 doubleTaps = self.detector.fired, error = self.tapError}
    return {copy = self:actionState("copy"), paste = self:actionState("paste"), tap = tap,
            accessibility = self.accessibility,
            secureInput = {on = self.secure.on, holder = self.secure.holder}}
  end

  -- The problems to show (⚠): fixed texts, no setting value beyond a shortcut's display form.
  function sc:problems()
    local out = {}
    for _, action in ipairs(Shortcuts.ACTIONS) do
      local parsed = self.parsed[action]
      if parsed and parsed.kind == "chord" then
        local st = self.hotkeys[action]:state(parsed.canonical)
        if st.error then
          out[#out + 1] = action .. " shortcut: " .. st.error
        elseif not st.bound then
          out[#out + 1] = action .. " shortcut " .. parsed.display .. " not bound"
        elseif not st.active then
          out[#out + 1] = action .. " shortcut " .. parsed.display .. " is shadowed by another Hammerspoon module"
        end
        if self.secure.on and Shortcut.isOptionOnly(parsed) then
          out[#out + 1] = action .. " shortcut " .. parsed.display .. " is withheld by macOS while "
            .. (self.secure.holder or "a process") .. " holds secure input: use a double tap (e.g. lalt lalt) "
            .. "or a chord with ⌃ or ⌘"
        end
      end
    end
    if next(self.targets) then
      if self.accessibility == false then
        out[#out + 1] = "double taps need Accessibility for Hammerspoon (System Settings › Privacy & Security › "
          .. "Accessibility)"
      elseif not tapEnabled(self.tap) then
        out[#out + 1] = "double taps: the key watcher is not running (" .. (self.tapError or "stopped") .. ")"
      end
    end
    return out
  end

  function sc:display(action)
    local parsed = self.parsed[action]
    return parsed and parsed.display or nil
  end

  return sc
end

return Shortcuts
