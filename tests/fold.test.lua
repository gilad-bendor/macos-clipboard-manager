local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Fold = T.require("fold")
local f = Fold.new(T.require("casefold_data"))
local fold, isBlank = f.fold, f.isBlank

T.test("final sigma: ΣΟΦΟΣ, σοφος and σοφοσ fold alike", function()
  T.eq(fold("ΣΟΦΟΣ"), fold("σοφος"))
  T.eq(fold("σοφος"), fold("σοφοσ"))
end)

T.test("sharp s: STRASSE, Straße and STRAẞE fold alike (full folding expands)", function()
  T.eq(fold("STRASSE"), fold("Straße"))
  T.eq(fold("Straße"), fold("STRAẞE"))
  T.eq(fold("ﬁle"), "file")
end)

T.test("default folding keeps dotless ı distinct from i", function()
  T.ok(fold("ı") ~= fold("i"))
end)

T.test("Cyrillic, Latin, Armenian; Hebrew as typed", function()
  T.eq(fold("ПРИВЕТ"), "привет")
  T.eq(fold("ÉCOLE"), "école")
  T.eq(fold("Ա"), fold("ա"))
  T.eq(fold("שלום"), "שלום")
end)

T.test("ASCII fast path lowers A-Z only", function()
  T.eq(fold("Hello, World! 123"), "hello, world! 123")
end)

T.test("malformed UTF-8 is left untouched, never an error", function()
  T.eq(fold("\200\201abc"), "\200\201abc")
  T.eq(fold("A\195"), "a\195")
  T.eq(fold("\255\254"), "\255\254")
end)

T.test("blank: ASCII whitespace and the Unicode spaces", function()
  T.ok(isBlank(""))
  T.ok(isBlank(" \t\r\n\v\f"))
  T.ok(isBlank("\194\160"))                    -- U+00A0
  T.ok(isBlank(" \226\128\128\226\128\139 "))  -- U+2000, U+200B
  T.ok(isBlank("\227\128\128"))                -- U+3000
  T.ok(isBlank("\239\187\191\n"))              -- U+FEFF
  T.ok(isBlank("\194\133\225\154\128\226\128\168\226\128\169\226\128\175\226\129\159"))
end)

T.test("not blank: any visible character, a control character, or other non-ASCII", function()
  T.no(isBlank(" a "))
  T.no(isBlank("\1"))
  T.no(isBlank("\194\160é"))
  T.no(isBlank("\226\128\140"))                -- U+200C is not in the list
  T.no(isBlank("\128"))                        -- a stray continuation byte
end)

T.test("the generated table: Unicode default full folding entries, all for code points >= 0x80", function()
  local data = T.require("casefold_data")
  local n = 0
  for k, v in pairs(data) do
    n = n + 1
    T.ok(k:byte(1) >= 0xC0, "key starts with a lead byte")
    T.ok(type(v) == "string" and #v > 0)
  end
  T.ok(n > 1500, "about 1,580 mappings, got " .. n)
end)

T.run()
