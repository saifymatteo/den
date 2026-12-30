local test = require("den.test")
local sse = require("den.sse")

-- The events of a stream that comes in these chunks.
local function read(...)
  local reader, seen = sse.reader(), {}
  for _, chunk in ipairs({ ... }) do
    for _, data in ipairs(reader(chunk)) do seen[#seen + 1] = data end
  end
  return seen
end

local stream = ": hello\nevent: a\ndata: one é\nid: 1\n\ndata:two\ndata:  2\n\nevent: b\n\ndata: [DONE]\n\n"

for _, line_end in ipairs({ "\n", "\r\n" }) do
  local text = stream:gsub("\n", line_end)
  test("reads a stream with " .. (#line_end == 1 and "LF" or "CRLF") .. ", split at any byte", function()
    local expected = { "one é", "two\n 2", "[DONE]" }
    for i = 0, #text do test.equal(read(text:sub(1, i), text:sub(i + 1)), expected) end
    local bytes = {}
    for i = 1, #text do bytes[i] = text:sub(i, i) end
    test.equal(read(table.unpack(bytes)), expected)
  end)
end

test("gives an event only when it is complete", function()
  local reader = sse.reader()
  test.equal(reader("data: a\n\ndata: b\n"), { "a" })
  test.equal(reader("\n"), { "b" })
end)
