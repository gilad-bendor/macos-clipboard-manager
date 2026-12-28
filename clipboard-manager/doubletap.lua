-- Double taps of a modifier key (pure): fed with flagsChanged events (keycode, flags, time), it reports a clean
-- double tap of one physical modifier key.
--
-- The rule: press, release, press, release of the same key; each press held at most TAP_MAX; release to the next
-- press at most GAP_MAX; no other modifier at any point. Anything else resets. It fires on the second release, so a
-- held second press (JetBrains' ⌥⌥-hold + arrows) never fires.
--
-- Only modifier events reach it: keyDown is never tapped (macOS hides typing from taps under secure input, and a
-- keyboard tap would see everything typed). So keys typed between two taps are invisible: ⌘C ⌘V typed fast looks
-- like ⌘⌘ (why the default shortcuts are Option keys).
local DoubleTap = {}

DoubleTap.TAP_MAX = 0.30
DoubleTap.GAP_MAX = 0.40

-- The physical modifier keys: keycode -> class, side.
DoubleTap.KEYS = {
  [55] = {"cmd", "left"}, [54] = {"cmd", "right"},
  [58] = {"alt", "left"}, [61] = {"alt", "right"},
  [59] = {"ctrl", "left"}, [62] = {"ctrl", "right"},
  [56] = {"shift", "left"}, [60] = {"shift", "right"},
}
local FLAGS = {"cmd", "alt", "ctrl", "shift", "fn"}

-- The keycodes a parsed double tap ({class, side}) listens to.
function DoubleTap.keycodesFor(parsed)
  local out = {}
  for kc, key in pairs(DoubleTap.KEYS) do
    if key[1] == parsed.class and (parsed.side == nil or parsed.side == key[2]) then out[#out + 1] = kc end
  end
  table.sort(out)
  return out
end

-- opts: {onFire = fn(keycode), tapMax, gapMax}. d:event(keycode, flags, now): flags as hs.eventtap.event:getFlags()
-- gives them ({alt = true, ...}); now in seconds.
function DoubleTap.newDetector(opts)
  local tapMax, gapMax = opts.tapMax or DoubleTap.TAP_MAX, opts.gapMax or DoubleTap.GAP_MAX
  local d = {s = {}, fired = 0}

  function d:reset() self.s = {} end

  function d:event(kc, flags, now)
    local key = DoubleTap.KEYS[kc]
    if not key then
      self.s = {}
      return
    end
    local held = 0
    for _, f in ipairs(FLAGS) do
      if flags[f] then held = held + 1 end
    end
    local s = self.s
    if flags[key[1]] then
      if held ~= 1 then
        self.s = {}
        return
      end
      if s.phase == "up1" and s.kc == kc and now - s.t <= gapMax then
        s.phase = "down2"
      else
        s = {phase = "down1", kc = kc}
        self.s = s
      end
      s.t = now
    elseif s.kc ~= kc or held ~= 0 or now - (s.t or 0) > tapMax then
      self.s = {}
    elseif s.phase == "down1" then
      s.phase, s.t = "up1", now
    elseif s.phase == "down2" then
      self.s = {}
      self.fired = self.fired + 1
      opts.onFire(kc)
    else
      self.s = {}
    end
  end

  return d
end

return DoubleTap
