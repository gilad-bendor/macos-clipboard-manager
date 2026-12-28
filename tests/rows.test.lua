local T = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/lua-test.lua")
local Rows = T.require("rows")
local isBlank = T.require("fold").isBlank

T.test("title: the first non-blank line, trimmed", function()
  T.eq(Rows.title("\n  \n   hello world  \nsecond"), "hello world")
  T.eq(Rows.title("\r\n\tfirst\r\nsecond"), "first")
  T.eq(Rows.title("one line"), "one line")
end)

T.test("title: Unicode-blank lines are skipped with isBlank", function()
  T.eq(Rows.title("\194\160\nreal", 100, isBlank), "real")
end)

T.test("title: tabs and control characters become spaces", function()
  T.eq(Rows.title("a\tb\1c"), "a b c")
end)

T.test("title: a UTF-8-safe cut with an ellipsis", function()
  T.eq(Rows.title(string.rep("é", 10), 4), "éééé…")
  T.eq(Rows.title("abcdef", 6), "abcdef")
  T.eq(Rows.title("abcdefg", 6), "abcdef…")
  T.eq(Rows.title("ש" .. string.rep("x", 200), 3), "שxx…")
end)

T.test("title: a huge single line is cut without scanning it all", function()
  local t = Rows.title(string.rep("ab", 200000), 100)
  T.eq(utf8.len(t), 101)
end)

T.test("title: only blank lines", function()
  T.eq(Rows.title(" \n \n"), "(blank)")
  T.eq(Rows.title("\1\2"), "(blank)", "control characters only")
end)

T.test("age", function()
  T.eq(Rows.age(-5), "just now")
  T.eq(Rows.age(59), "just now")
  T.eq(Rows.age(60), "1 min ago")
  T.eq(Rows.age(3599), "59 min ago")
  T.eq(Rows.age(3600), "1 h ago")
  T.eq(Rows.age(86399), "23 h ago")
  T.eq(Rows.age(86400 * 3), "3 d ago")
end)

T.test("size: characters (not bytes), then lines when more than one", function()
  T.eq(Rows.size("a"), "1 char")
  T.eq(Rows.size("héllo"), "5 chars")
  T.eq(Rows.size("a\nb\n"), "4 chars · 2 lines")
  T.eq(Rows.size("a\nb\nc"), "5 chars · 3 lines")
  T.eq(Rows.size("\200\201"), "2 chars")
end)

T.test("bytes", function()
  T.eq(Rows.bytes(10), "10 B")
  T.eq(Rows.bytes(256 * 1024), "256 KB")
  T.eq(Rows.bytes(1258291), "1.2 MB")
end)

T.test("subText and choices: app, age, size; the id maps back; never the full text", function()
  local clip = {id = 7, text = "first line\n" .. string.rep("x", 500), app = "Terminal", touchedAt = 1000}
  T.eq(Rows.subText(clip, 1000 + 120), "Terminal · 2 min ago · 511 chars · 2 lines")
  T.eq(Rows.subText({id = 1, text = "a", touchedAt = 0}, 0), "unknown app · just now · 1 char")
  local choices = Rows.choices({clip}, 1000)
  T.eq(#choices, 1)
  T.eq(choices[1].id, 7)
  T.eq(choices[1].text, "first line")
  for _, v in pairs(choices[1]) do T.no(type(v) == "string" and v:find("xxxx", 1, true), "no full text") end
end)

T.run()
