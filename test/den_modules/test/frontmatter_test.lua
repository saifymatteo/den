local test = require("den.test")
local parse = require("den.frontmatter").parse

local text = [[
---
name: tdd  # by hand
url: http://x/#top
double: "say \"hi\" # now"
single: 'it''s'
long: one
  two
folded: >-
  Issue # 1

  and "more"
block: |
  a
  b
empty:
my-key_2: true
---
Body.
---
End.
]]

test("reads plain, quoted and block values, and the text after them", function()
  for _, source in ipairs({ text, (text:gsub("\n", "\r\n")) }) do
    local fields, body = parse(source)
    test.equal(fields, {
      name = "tdd", url = "http://x/#top", double = 'say "hi" # now', single = "it's", long = "one two",
      folded = 'Issue # 1 and "more"', block = "a b", empty = "", ["my-key_2"] = "true",
    })
    test.equal(body, "Body.\n---\nEnd.\n")
  end
end)

test("gives nil for a text without it", function()
  test.equal(parse("Body."), nil)
  test.equal(parse("---\nname: x\n"), nil)
  test.equal(parse("\n---\na: b\n---\n"), nil)
end)
