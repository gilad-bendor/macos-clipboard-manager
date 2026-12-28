-- One chord shortcut (glue): bind, rebind, report. shortcuts.lua keeps one per action; double taps are not chords
-- and are bound by shortcuts.lua's event tap instead.
--
-- A rebind is safe: the same canonical form (or the same hs.hotkey idx) is a no-op; a new shortcut is created
-- disabled, refused if another Hammerspoon module holds that key (never shadowed), and enabled before the old
-- binding is deleted, so a failed rebind keeps the binding that worked. Hotkeys are deleted, never just disabled:
-- hs.hotkey keeps every object it created until it is deleted.
local Hotkey = {}

-- deps: {hs, log, parse = Shortcut.parse, onPress = fn, alert = fn(text)}
function Hotkey.new(deps)
  local hs, log = deps.hs, deps.log
  local k = {current = nil, error = nil, alerted = {}}

  local function fail(parsed, message)
    k.error = message
    log.w("hotkey %s not bound: %s", parsed.display, message)
    local key = parsed.canonical .. "|" .. message
    if not k.alerted[key] then
      k.alerted[key] = true
      deps.alert("Clipboard manager: " .. message .. ". Its menu-bar item still opens the history.")
    end
    return false
  end

  local function deleteHotkey(hk)
    pcall(function() hk:delete() end)
  end

  -- The enabled hotkey another module holds on this idx, if any.
  local function holder(idx)
    for _, other in ipairs(hs.hotkey.getHotkeys()) do
      if other.idx == idx then return other end
    end
  end

  -- spec: a chord (canonical, from settings.lua), or nil / a double tap: no chord, the current one is deleted.
  -- --> bound (boolean)
  function k:apply(spec)
    local parsed = spec and deps.parse(spec)
    if not parsed or parsed.kind ~= "chord" then
      self:delete()
      return false
    end
    if self.current and self.current.canonical == parsed.canonical then
      self.error = nil
      return true
    end

    local ok, candidate = pcall(hs.hotkey.new, parsed.mods, parsed.key, deps.onPress)
    if not ok or type(candidate) ~= "table" then
      return fail(parsed, parsed.display .. " could not be created (is the key on this keyboard layout?)")
    end
    if self.current and candidate.idx == self.current.idx then
      deleteHotkey(candidate)
      self.error = nil
      return true
    end
    local other = holder(candidate.idx)
    if other and (not self.current or other ~= self.current.hk) then
      deleteHotkey(candidate)
      return fail(parsed, parsed.display .. " is already a Hammerspoon hotkey of another module")
    end
    local enabledOk, enabled = pcall(function() return candidate:enable() end)
    if not enabledOk or enabled == nil then
      -- Not hs.hotkey.assignable: it creates a hotkey of its own that it never deletes.
      deleteHotkey(candidate)
      local okSys, sys = pcall(hs.hotkey.systemAssigned, parsed.mods, parsed.key)
      local why = (okSys and sys) and " (macOS uses it)" or " (another app may hold it)"
      return fail(parsed, parsed.display .. " could not be registered" .. why)
    end
    if self.current then deleteHotkey(self.current.hk) end
    self.current = {hk = candidate, idx = candidate.idx, canonical = parsed.canonical, display = parsed.display}
    self.error = nil
    log.i("hotkey bound: %s", parsed.display)
    return true
  end

  function k:delete()
    if self.current then
      local hk = self.current.hk
      self.current = nil
      deleteHotkey(hk)
    end
    self.error = nil
  end

  -- Our hotkey is active when it is the one hs.hotkey reports for its key: a module loaded later can shadow it.
  function k:isActive()
    if not self.current then return false end
    local ok, other = pcall(holder, self.current.idx)
    return ok and other == self.current.hk
  end

  function k:state(wanted)
    local parsed = wanted and deps.parse(wanted)
    return {
      canonical = self.current and self.current.canonical or (parsed and parsed.canonical) or nil,
      display = self.current and self.current.display or (parsed and parsed.display) or nil,
      bound = self.current ~= nil,
      active = self:isActive(),
      error = self.error,
    }
  end

  return k
end

return Hotkey
