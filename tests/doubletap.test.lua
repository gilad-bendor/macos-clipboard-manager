local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local DoubleTap = T.require("doubletap")

local LALT, RALT, LCMD, LSHIFT = 58, 61, 55, 56

-- A detector on a fake clock: down(kc, t) / up(kc, t) at absolute times; fired lists the keycodes.
local function detector()
  local fired = {}
  local d = DoubleTap.newDetector({onFire = function(kc) fired[#fired + 1] = kc end})
  local CLASS = {[LALT] = "alt", [RALT] = "alt", [LCMD] = "cmd", [LSHIFT] = "shift"}
  local api = {fired = fired, d = d}
  function api.down(kc, t, flags) d:event(kc, flags or {[CLASS[kc]] = true}, t) end
  function api.up(kc, t, flags) d:event(kc, flags or {}, t) end
  function api.double(kc, t0, hold, gap, hold2)
    hold, gap = hold or 0.1, gap or 0.15
    api.down(kc, t0); api.up(kc, t0 + hold)
    api.down(kc, t0 + hold + gap); api.up(kc, t0 + hold + gap + (hold2 or hold))
  end
  return api
end

T.test("a clean double tap fires once, on the second release, with its keycode", function()
  local x = detector()
  x.down(LALT, 0); x.up(LALT, 0.1); x.down(LALT, 0.25)
  T.eq(x.fired, {}, "not before the second release")
  x.up(LALT, 0.35)
  T.eq(x.fired, {LALT})
  x.double(RALT, 5)
  T.eq(x.fired, {LALT, RALT})
  T.eq(x.d.fired, 2)
end)

T.test("the limits: presses up to 0.30 s and a gap up to 0.40 s fire; beyond, they do not", function()
  local x = detector()
  x.double(LALT, 0, 0.29, 0.39)
  T.eq(#x.fired, 1, "just within the limits")
  x.double(LALT, 10, 0.31)
  T.eq(#x.fired, 1, "a slow first press")
  x.double(LALT, 20, 0.1, 0.41)
  T.eq(#x.fired, 1, "a long gap")
  x.double(LALT, 30, 0.1, 0.15, 0.31)
  T.eq(#x.fired, 1, "a held second press (⌥⌥-hold)")
end)

T.test("another modifier at any point resets", function()
  local x = detector()
  x.down(LALT, 0); x.down(LSHIFT, 0.05, {alt = true, shift = true}); x.up(LSHIFT, 0.08, {alt = true})
  x.up(LALT, 0.1); x.down(LALT, 0.2); x.up(LALT, 0.3)
  T.eq(x.fired, {}, "⇧ during the first press")
  x.down(LALT, 10, {alt = true, cmd = true}); x.up(LALT, 10.1); x.down(LALT, 10.2); x.up(LALT, 10.3)
  T.eq(x.fired, {}, "⌘ already held at the first press")
  x.down(LALT, 20); x.up(LALT, 20.1); x.down(LALT, 20.2); x.up(LALT, 20.3, {cmd = true})
  T.eq(x.fired, {}, "a modifier still held at the last release")
  x.down(LALT, 30); x.up(LALT, 30.1); x.down(LALT, 30.2, {alt = true, fn = true}); x.up(LALT, 30.3)
  T.eq(x.fired, {}, "fn")
end)

T.test("mixed sides, other keys between, and non-modifier keycodes reset", function()
  local x = detector()
  x.down(LALT, 0); x.up(LALT, 0.1); x.down(RALT, 0.2); x.up(RALT, 0.3)
  T.eq(x.fired, {}, "left then right")
  x.down(LALT, 10); x.up(LALT, 10.1); x.d:event(57, {}, 10.15); x.down(LALT, 10.2); x.up(LALT, 10.3)
  T.eq(x.fired, {}, "caps lock between")
  x.down(LALT, 20); x.up(LALT, 20.1); x.down(LCMD, 20.15); x.up(LCMD, 20.18); x.down(LALT, 20.2); x.up(LALT, 20.3)
  T.eq(x.fired, {}, "⌘ tapped between")
end)

T.test("a triple tap fires once; four taps fire twice", function()
  local x = detector()
  x.double(LALT, 0)
  x.down(LALT, 0.5); x.up(LALT, 0.6)
  T.eq(#x.fired, 1)
  x.down(LALT, 0.75); x.up(LALT, 0.85)
  T.eq(#x.fired, 2, "the third and fourth taps are a double of their own")
end)

T.test("a release without a press, or an out-of-order event, never fires", function()
  local x = detector()
  x.up(LALT, 0); x.up(LALT, 0.1); x.down(LALT, 0.2); x.up(LALT, 0.3)
  T.eq(x.fired, {})
end)

T.test("keycodesFor: one side, or both", function()
  T.eq(DoubleTap.keycodesFor({class = "alt", side = "left"}), {58})
  T.eq(DoubleTap.keycodesFor({class = "alt", side = "right"}), {61})
  T.eq(DoubleTap.keycodesFor({class = "cmd"}), {54, 55})
  T.eq(DoubleTap.keycodesFor({class = "shift"}), {56, 60})
  T.eq(DoubleTap.keycodesFor({class = "ctrl"}), {59, 62})
end)

T.run()
