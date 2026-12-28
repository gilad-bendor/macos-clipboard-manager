local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Policy = T.require("capture_policy")
local isBlank = T.require("fold").isBlank

local TEXT = {"public.utf8-plain-text"}

T.test("beforeRead: our own write first", function()
  T.eq({Policy.beforeRead({own = true, types = TEXT})}, {false, "own-write"})
  T.eq({Policy.beforeRead({own = true, types = {"org.nspasteboard.ConcealedType"}})}, {false, "own-write"})
end)

T.test("beforeRead: nil, non-table AND empty types mean unknown: no-metadata", function()
  T.eq({Policy.beforeRead({own = false, types = nil})}, {false, "no-metadata"})
  T.eq({Policy.beforeRead({own = false, types = "x"})}, {false, "no-metadata"})
  T.eq({Policy.beforeRead({own = false, types = {}})}, {false, "no-metadata"})
end)

T.test("beforeRead: a marker anywhere in the union of types", function()
  for _, marker in ipairs(Policy.IGNORED_TYPES) do
    T.eq({Policy.beforeRead({own = false, types = {"public.utf8-plain-text", "public.html", marker}})},
      {false, "concealed"}, marker)
  end
end)

T.test("beforeRead: plain text passes", function()
  T.eq(Policy.beforeRead({own = false, types = {"public.utf8-plain-text", "public.rtf"}}), true)
end)

T.test("afterRead: no-text, blank, too-large, in that order", function()
  T.eq({Policy.afterRead({text = nil}, isBlank)}, {false, "no-text"})
  T.eq({Policy.afterRead({text = ""}, isBlank)}, {false, "blank"})
  T.eq({Policy.afterRead({text = " \194\160 \n"}, isBlank)}, {false, "blank"})
  T.eq({Policy.afterRead({text = string.rep(" ", Policy.MAX_CLIP_BYTES + 1)}, isBlank)}, {false, "blank"})
  T.eq({Policy.afterRead({text = string.rep("a", Policy.MAX_CLIP_BYTES + 1)}, isBlank)}, {false, "too-large"})
  T.eq(Policy.afterRead({text = string.rep("a", Policy.MAX_CLIP_BYTES)}, isBlank), true)
end)

T.test("afterRead: a text with a NUL is refused (the native JSON writer would change it)", function()
  T.eq({Policy.afterRead({text = "a\0b"}, isBlank)}, {false, "contains-nul"})
  T.eq({Policy.afterRead({text = "\0"}, isBlank)}, {false, "contains-nul"})
  T.eq(Policy.afterRead({text = "a\1b"}, isBlank), true, "other control characters are kept")
end)

T.test("hasText: the plain-text type is offered", function()
  T.ok(Policy.hasText(TEXT))
  T.no(Policy.hasText({"public.png"}))
  T.no(Policy.hasText(nil))
end)

T.run()
