local test = require("den.test")
local rewrite = require("rewrite")

local mark = '"cache_control":{"type":"ephemeral","ttl":"1h"}'

local function text(value) return '{"type":"text","text":"' .. value .. '"}' end
local function marked(value) return '{"type":"text","text":"' .. value .. '",' .. mark .. "}" end
local function message(role, ...) return '{"role":"' .. role .. '","content":[' .. table.concat({ ... }, ",") .. "]}" end
local function request(...) return '{"model":"m","messages":[' .. table.concat({ ... }, ",") .. '],"stream":true}' end

-- A line of den's history, as Claude Code gets it on stdin.
local function line(role, value)
  return { type = role, message = { role = role, content = { { type = "text", text = value } } } }
end

-- Rewrites `body` for a history of these lines.
local function run(body, lines, more)
  local history = { lines = lines, natives = {} }
  for key, value in pairs(more or {}) do history[key] = value end
  return rewrite.request(body, history)
end

test("den's own content replaces what Claude Code added, with one mark at the end", function()
  local body = run(request(message("user", text("a reminder of Claude Code"), text("hi"))), { line("user", "hi") })
  -- The first text block of Claude Code stands for den's block, and the rest is dropped.
  test.equal(body, request(message("user", marked("hi"))))
end)

test("the system prompt keeps one mark, on its last block", function()
  local system = '{"system":[' .. marked("a") .. "," .. text("b") .. '],"messages":['
  local body = run(system .. message("user", text("hi")) .. "]}", { line("user", "hi") })
  test.equal(body, '{"system":[' .. text("a") .. "," .. marked("b") .. '],"messages":[' .. message("user", marked("hi")) .. "]}")
end)

test("a tool result loses the reminders inside it, and is found by its id", function()
  local result = '{"type":"tool_result","tool_use_id":"%s","content":"%s"}'
  local lines = { { type = "user", message = { role = "user",
    content = { { type = "tool_result", tool_use_id = "t2", content = "two" } } } } }
  local body = run(request(message("user", result:format("t1", "one"), result:format("t2", "two <reminder>"))), lines)
  test.equal(body, request(message("user", (result:format("t2", "two"):gsub("}$", "," .. mark:gsub("%%", "%%%%") .. "}")))))
end)

test("it returns the system messages of the first request, and puts given ones back", function()
  local first = request(message("user", text("one")), message("system", text("Monday")))
  local body, kept = run(first, { line("user", "one") })
  test.equal(body, request(message("user", text("one")), message("system", marked("Monday"))))
  test.equal(kept, "[" .. message("system", text("Monday")) .. "]")

  local lines = { line("user", "one"), line("assistant", "ok"), line("user", "two") }
  local later = request(message("user", text("one")), message("system", text("Tuesday")),
    message("assistant", text("ok")), message("user", text("two")))
  local changed, same = run(later, lines, { system_messages = kept })
  test.contains(changed, "Monday")
  test.equal(changed:find("Tuesday", 1, true), nil)
  test.equal(same, kept)
end)

test("it keeps nothing from one request to the next, and does not change what it gets", function()
  local lines = { line("user", "one") }
  local natives = {}
  local monday = request(message("user", text("one")), message("system", text("Monday")))
  local tuesday = request(message("user", text("one")), message("system", text("Tuesday")))
  local before = den.json.encode(lines)
  local first = run(monday, lines, { natives = natives })
  local other, kept = run(tuesday, lines, { natives = natives })
  test.contains(other, "Tuesday")
  test.contains(kept, "Tuesday")
  test.equal(run(monday, lines, { natives = natives }), first)
  test.equal(den.json.encode(lines), before)
  test.equal(natives, {})
end)

test("the signed thinking of a reply comes back, although Claude Code dropped it", function()
  local reply = line("assistant", "ok")
  local thinking = '{"type":"thinking","thinking":"","signature":"abc"}'
  local natives = { [reply] = den.json.decode("[" .. thinking .. "," .. text("ok") .. "]") }
  local body = run(request(message("user", text("one")), message("assistant", text("ok")), message("user", text("two"))),
    { line("user", "one"), reply, line("user", "two") }, { natives = natives })
  test.equal(body, request(message("user", text("one")), message("assistant", thinking, text("ok")),
    message("user", marked("two"))))
end)

test("a plan replaces the tools and puts its changes before their reply, or at the end", function()
  local tools = '[{"name":"mcp__den__read"}]'
  local plan = { native_tools = den.json.decode(tools), injections = {
    { before = 0, blocks = { den.json.decode(text("early")) } },
    { blocks = { den.json.decode(text("late")) } },
  } }
  local body = run('{"tools":[],"messages":[' .. message("user", text("one")) .. "," .. message("assistant", text("ok")) .. ","
    .. message("user", text("two")) .. "]}", { line("user", "one"), line("assistant", "ok"), line("user", "two") },
    { plan = plan })
  test.equal(body, '{"tools":' .. tools .. ',"messages":[' .. table.concat({ message("user", text("one")),
    message("system", text("early")), message("assistant", text("ok")), message("user", text("two")),
    message("system", marked("late")) }, ",") .. "]}")
  test.equal(den.json.encode(plan.injections[2].blocks), "[" .. text("late") .. "]")
end)

test("a request that does not fit den's history raises", function()
  local two = request(message("user", text("one")), message("user", text("two")))
  test.fails(function() run(two, { line("user", "one") }) end, "has 2 user messages where den's history has 1")
  test.fails(function() run(request(message("assistant", text("ok"))), {}) end, "missing its initial user message")
  test.fails(function() run(request(message("user")), { line("user", "one") }) end, "lost a text block in user message 0")
  local plan = { native_tools = {}, injections = { { before = 1, blocks = {} } } }
  test.fails(function() run(request(message("user", text("one"))), { line("user", "one") }, { plan = plan }) end,
    "lost an assistant boundary")
end)

test("a body that is no request with messages goes through unchanged", function()
  for _, body in ipairs({ "not JSON", "[1]", '{"model":"m"}' }) do
    local same, kept = run(body, {}, { system_messages = "kept" })
    test.equal(same, body)
    test.equal(kept, "kept")
  end
end)
