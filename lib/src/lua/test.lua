-- den.test: what a test file of `den test` uses. This file is the main chunk of the Lua state in which a test runs,
-- beside the state of the extension and with the same capabilities, modules and limits. Each test gets a state,
-- a den and directories of its own. lib/src/extension_tests.dart serves the `test.*` requests.
local test = {}

-- An error names the place at `level`: 2 is the caller of a function that ends with `return ask(...)`.
local function ask(op, args, level)
  local reply = den.json.decode(coroutine.yield(den.json.encode({ op = "test." .. op, args = args or {} })))
  if reply.error then error(reply.error, level or 2) end
  return reply.value
end

-- Calls a function of the test file. When it ends with `return den.fs.read(...)`, Lua has no line for an error there;
-- without the pcall it would name the line of this file.
local function call(fn)
  local ok, value = pcall(fn)
  if not ok then error(value, 0) end
  return value
end

local job = ask("job") -- {file, name}: the module with the tests, and the test to run; no name: only list them
local chosen -- the function of that test
local defined = false -- whether the test file ran to its end

--- Defines a test: test(name, fn) or test(name, options, fn). den runs the file once for each test, and once before
--- to find the names, so each name is unique in its file. The options, all of them optional:
--- files = {[path] = text}: files that exist before the extension loads. A path starts at the working directory,
---   or at the home directory with "~/"; the data directory of den is "~/.den".
--- env = {NAME = text}: variables for den.env and for processes. den.json.null removes one, such as HOME.
--- settings = {key = value}: the options that extension.json declares, also those of type "secret".
--- interactive = true: as in the TUI. Default: as in `den -p`.
--- forms = true: the client can show forms, as the TUI. Default: as in `den -p`. test.answers answers them.
--- terminal = false, with interactive = true: someone drives den, but den owns no terminal. Default: as interactive.
--- provider = name: the provider that answers. Default: "echo", which plays test.replies.
--- timeout = ms: the limit of the test. Default: 30000.
setmetatable(test, {
  __call = function(_, name, options, fn)
    if fn == nil then options, fn = {}, options end
    if type(name) ~= "string" or type(options) ~= "table" or type(fn) ~= "function" then
      error("use test(name, function) or test(name, options, function)", 2)
    end
    if defined then error("a test cannot define another test", 2) end
    if job.name then
      if job.name == name then chosen = fn end
      return
    end
    local _, place = pcall(error, "", 3) -- "<file>:<line>: " of the caller
    ask("define", { name = name, options = options, place = place:match("(.*): $") }, 3)
  end,
})

--- Calls a tool of the extension and returns {content, is_error, images}, as the model would get it. An error in
--- the tool is a result with is_error. No hook runs, except for the calls that the tool makes with call.run: for a
--- whole turn, use test.replies and test.prompt.
function test.tool(name, input) return ask("tool", { name = name, input = input or {} }) end

--- Sends an event to the handlers of the extension. `data` is what they get; den adds nothing to it. Returns what
--- their answers combine to: prompt: {text, notes, received}; before_turn: {system, messages}, the text for the system prompt or nil, and the list of messages;
--- before_reply: the list of messages; deferred_tools: the list of notes; before_compact: false, {summary, keep} or nil;
--- tool_call: the reason of the block, or nil; tool_output and compact: the text; tool_result: the result; else
--- nil. Raises when a handler fails.
function test.event(name, data) return ask("event", { name = name, data = data or {} }) end

--- Runs /name with `args`, a text, and returns its answer or nil: a text, or its list as data: {title, empty, rows,
--- actions = {{key, label}}}. The id of each row is a text there, and its values are {{text, color}}. Commands of den work too, such as "reload".
--- Raises when the command fails. When it sends a prompt, this waits for the end of the turn.
function test.command(name, args) return ask("command", { name = name, args = args or "" }) end

--- Presses `key`, such as "enter" or "ctrl+x", on the row `id` of the list that test.command(name) gave last. Returns
--- the text of the action or nil, and the list after it. Raises when the action fails.
function test.action(name, key, id)
  local answer = ask("action", { command = name, key = key, row = tostring(id) }, 3)
  return answer.text, answer.list
end

--- Adds replies of the model, one for each call: {{text, thinking, tool_calls = {{id, name, input}}, usage}, ...}.
function test.replies(replies) return ask("replies", { replies = replies }) end

--- Adds answers of the user to forms, one for each form in the order in which they open: {{action, answers, clarify},
--- ...}, as den.ui.form returns them. action: "submit" (the default), "decline" or "cancel". {reason = "cancelled"}
--- cancels the turn in place of an answer, for a form that opens in test.prompt. A form without an answer stays open. test.messages("form") has the forms. Needs the option `forms`.
function test.answers(answers) return ask("answers", { answers = answers }) end

--- Sends a prompt as the user does, waits for the end of the turn and returns the last text of the model.
--- Raises when the turn fails, also when no reply is left, and for each other error of den during the turn, such as
--- a before_turn handler that fails. `stop` handlers run after the turn: send them their event with test.event.
function test.prompt(text) return ask("prompt", { text = text }) end

--- The messages of one type that den sent to its client since the start, oldest first: "widget", "status",
--- "prompt", "tool_output", "error", ... lib/src/core/protocol.dart lists all with their fields.
function test.messages(type) return ask("messages", { type = type }) end

--- Writes a file, with the paths of the option `files`. Needs no capability.
function test.write(path, text) return ask("write", { path = path, content = text }) end

--- The text of a file, or nil when there is none. Needs no capability.
function test.read(path) return ask("read", { path = path }) end

--- Calls `fn` until it returns a value that is not nil or false, and returns that. Raises after 5 seconds.
function test.wait(fn)
  local limit = den.now() + 5000
  while true do
    local value = call(fn)
    if value then return value end
    if den.now() > limit then error("test.wait: nothing came in 5 seconds", 2) end
    den.sleep(10)
  end
end

---------------------------------------------------------------- checks
local function show(value)
  if type(value) == "string" then return den.json.encode(value) end
  if type(value) ~= "table" or value == den.json.null then return tostring(value) end
  local parts = {}
  for _, item in ipairs(value) do parts[#parts + 1] = show(item) end
  local count, named = #parts, {}
  for key, item in pairs(value) do
    if math.type(key) ~= "integer" or key < 1 or key > count then
      named[#named + 1] = (type(key) == "string" and key or "[" .. tostring(key) .. "]") .. " = " .. show(item)
    end
  end
  table.sort(named)
  table.move(named, 1, #named, #parts + 1, parts)
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function lines(text)
  local all = {}
  for line in (text .. "\n"):gmatch("(.-)\n") do all[#all + 1] = line end
  return all
end

-- The first difference: its place and the two values there. Nothing when the values are equal.
local function difference(actual, expected, place)
  if actual == expected then return end
  if type(actual) == "string" and type(expected) == "string" and (actual .. expected):find("\n") then
    local a, b = lines(actual), lines(expected)
    for i = 1, math.max(#a, #b) do
      if a[i] ~= b[i] then return place .. (place == "" and "" or ", ") .. "line " .. i, a[i], b[i] end
    end
  end
  local tables = type(actual) == "table" and type(expected) == "table"
  if not tables or actual == den.json.null or expected == den.json.null then return place, actual, expected end
  local keys, seen = {}, {}
  for _, side in ipairs({ expected, actual }) do
    for key in pairs(side) do
      if not seen[key] then keys[#keys + 1], seen[key] = key, true end
    end
  end
  table.sort(keys, function(a, b)
    if math.type(a) == "integer" and math.type(b) == "integer" then return a < b end
    return tostring(a) < tostring(b)
  end)
  for _, key in ipairs(keys) do
    local part = type(key) == "string" and "." .. key or "[" .. tostring(key) .. "]"
    local at, a, b = difference(actual[key], expected[key], place .. part)
    if at then return at, a, b end
  end
end

--- Checks that two values are equal; tables by their content.
function test.equal(actual, expected)
  local place, a, b = difference(actual, expected, "")
  if not place then return end
  local at = place == "" and "" or " at " .. place
  error("not equal" .. at .. "\n  expected: " .. show(b) .. "\n  actual:   " .. show(a), 2)
end

--- Checks that `text` holds `part`, letter by letter.
function test.contains(text, part)
  if type(text) == "string" and text:find(part, 1, true) then return end
  error("does not contain\n  expected: " .. show(part) .. "\n  actual:   " .. show(text), 2)
end

--- Checks that `fn` raises an error, and that its message holds `part` if given. Returns the message.
function test.fails(fn, part)
  local ok, problem = pcall(fn)
  if ok then error("expected an error, but there was none", 2) end
  problem = tostring(problem)
  if part and not problem:find(part, 1, true) then
    error("another error\n  expected: " .. show(part) .. "\n  actual:   " .. show(problem), 2)
  end
  return problem
end

local require_module = require
function require(name)
  if name == "den.test" then return test end
  return require_module(name)
end

require(job.file)
defined = true
if job.name and not chosen then error("the file did not define this test again; use the same names in each run", 0) end
if chosen then call(chosen) end
