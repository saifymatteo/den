-- den prelude: runs first in every extension state, before the extension. docs/extensions.md is the guide for
-- authors, and types/den.lua has the types for their editors.
-- Host functions yield a JSON request from the task coroutine; the core
-- serves it and resumes the coroutine with a JSON reply.

local raw_load = load
-- Text chunks only: binary chunks can break the sandbox.
load = function(chunk, name, _, env) return raw_load(chunk, name, "t", env) end

---------------------------------------------------------------- JSON
local json = {}

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function encode_string(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    return escapes[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

local function is_array(t)
  local n = #t
  if n == 0 then return false end
  local count = 0
  for _ in pairs(t) do count = count + 1 end
  return count == n
end

-- Decoded values carry a hidden metatable: arrays share `array_mt` (so an
-- empty array stays an array), objects get `{ order = {keys...} }`.
local array_mt = {}

local encode_value
encode_value = function(v, out)
  local kind = type(v)
  if v == nil or v == json.null then
    out[#out + 1] = "null"
  elseif kind == "boolean" then
    out[#out + 1] = tostring(v)
  elseif kind == "number" then
    if v ~= v or v == math.huge or v == -math.huge then error("json: cannot encode " .. tostring(v)) end
    out[#out + 1] = math.type(v) == "integer" and string.format("%d", v) or string.format("%.17g", v)
  elseif kind == "string" then
    out[#out + 1] = encode_string(v)
  elseif kind == "table" then
    local mt = getmetatable(v)
    if mt == array_mt or (mt == nil and is_array(v)) then
      out[#out + 1] = "["
      for i = 1, #v do
        if i > 1 then out[#out + 1] = "," end
        encode_value(v[i], out)
      end
      out[#out + 1] = "]"
    else
      out[#out + 1] = "{"
      local first = true
      local function put(k, item)
        if not first then out[#out + 1] = "," end
        first = false
        out[#out + 1] = encode_string(k)
        out[#out + 1] = ":"
        encode_value(item, out)
      end
      local order = mt and mt.order
      local seen = {}
      if order then
        for _, k in ipairs(order) do
          local item = rawget(v, k)
          if item == nil and mt.nulls[k] then item = json.null end
          if item ~= nil then
            seen[k] = true
            put(k, item)
          end
        end
      end
      -- Keys without a recorded place (built in Lua) follow, sorted: stable bytes.
      local extra = {}
      for k in pairs(v) do
        if type(k) ~= "string" then error("json: object keys must be strings") end
        if not seen[k] then extra[#extra + 1] = k end
      end
      table.sort(extra)
      for _, k in ipairs(extra) do put(k, v[k]) end
      out[#out + 1] = "}"
    end
  else
    error("json: cannot encode a " .. kind)
  end
end

--- Encodes a Lua value. An empty table becomes `{}`.
function json.encode(v)
  local out = {}
  encode_value(v, out)
  return table.concat(out)
end

--- Stands for JSON null where nil cannot (inside arrays).
json.null = setmetatable({}, { __tostring = function() return "null" end })

local decode_value

local function skip(s, i) return s:find("[^ \t\r\n]", i) or #s + 1 end

local function decode_error(s, i, what) error(string.format("json: %s at position %d", what, i), 0) end

local function decode_string(s, i)
  local parts, j = {}, i + 1
  while true do
    local k = s:find('["\\]', j)
    if not k then decode_error(s, i, "unterminated string") end
    parts[#parts + 1] = s:sub(j, k - 1)
    if s:sub(k, k) == '"' then return table.concat(parts), k + 1 end
    local c = s:sub(k + 1, k + 1)
    local simple = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
    if simple[c] then
      parts[#parts + 1] = simple[c]
      j = k + 2
    elseif c == "u" then
      local code = tonumber(s:sub(k + 2, k + 5), 16)
      if not code then decode_error(s, k, "bad unicode escape") end
      j = k + 6
      if code >= 0xD800 and code <= 0xDBFF and s:sub(j, j + 1) == "\\u" then
        local low = tonumber(s:sub(j + 2, j + 5), 16)
        if low and low >= 0xDC00 and low <= 0xDFFF then
          code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
          j = j + 6
        end
      end
      parts[#parts + 1] = utf8.char(code)
    else
      decode_error(s, k, "bad escape")
    end
  end
end

decode_value = function(s, i)
  i = skip(s, i)
  local c = s:sub(i, i)
  if c == "{" then
    -- A null member reads as nil (as before) and is recorded in `nulls`, so
    -- encode writes it back in place until Lua sets a value.
    local obj, order, nulls, n = {}, {}, {}, 0
    setmetatable(obj, { order = order, nulls = nulls })
    i = skip(s, i + 1)
    if s:sub(i, i) == "}" then return obj, i + 1 end
    while true do
      if s:sub(i, i) ~= '"' then decode_error(s, i, "expected a key") end
      local key
      key, i = decode_string(s, i)
      i = skip(s, i)
      if s:sub(i, i) ~= ":" then decode_error(s, i, "expected ':'") end
      if obj[key] == nil and not nulls[key] then
        n = n + 1
        order[n] = key
      end
      local value
      value, i = decode_value(s, i + 1)
      if value == json.null then
        obj[key], nulls[key] = nil, true
      else
        obj[key], nulls[key] = value, nil
      end
      i = skip(s, i)
      local sep = s:sub(i, i)
      if sep == "}" then return obj, i + 1 end
      if sep ~= "," then decode_error(s, i, "expected ',' or '}'") end
      i = skip(s, i + 1)
    end
  elseif c == "[" then
    local arr, n = setmetatable({}, array_mt), 0
    i = skip(s, i + 1)
    if s:sub(i, i) == "]" then return arr, i + 1 end
    while true do
      n = n + 1
      arr[n], i = decode_value(s, i)
      i = skip(s, i)
      local sep = s:sub(i, i)
      if sep == "]" then return arr, i + 1 end
      if sep ~= "," then decode_error(s, i, "expected ',' or ']'") end
      i = i + 1
    end
  elseif c == '"' then
    return decode_string(s, i)
  elseif s:sub(i, i + 3) == "true" then
    return true, i + 4
  elseif s:sub(i, i + 4) == "false" then
    return false, i + 5
  elseif s:sub(i, i + 3) == "null" then
    return json.null, i + 4
  end
  local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
  if not num or num == "" then decode_error(s, i, "unexpected character") end
  return math.tointeger(tonumber(num)) or tonumber(num), i + #num
end

--- Decodes a JSON text. A null object member reads as nil; a null array item is
--- den.json.null. Objects and arrays
--- remember key order and emptiness for a byte-exact encode.
function json.decode(s)
  local value, i = decode_value(s, 1)
  if skip(s, i) <= #s then decode_error(s, i, "trailing data") end
  return value
end

---------------------------------------------------------------- host bridge
local handlers, handler_count = {}, 0

local function handler(fn)
  if type(fn) ~= "function" then error("expected a function", 3) end
  handler_count = handler_count + 1
  handlers[handler_count] = fn
  return handler_count
end

-- The "<file>:<line>: " of the extension code that called den: the first place outside of this file and the den
-- modules. A fixed error level cannot find it, because `return host(...)` is a tail call and leaves no level.
-- "" when that code is a tail call itself.
local function caller_place()
  local level = 2
  while true do
    local _, place = pcall(error, "", level)
    if not (place:find("^prelude:") or place:find("^den/")) then return place end
    level = level + 1
  end
end

-- Sends one request to the core and returns its value; raises its error.
local function host(op, args)
  local reply = json.decode(coroutine.yield(json.encode({ op = op, args = args or {} })))
  if reply.error then error(caller_place() .. reply.error, 0) end
  if reply.value == json.null then return nil end
  return reply.value
end

den = { json = json, fs = {}, proc = {} }

--- Registers a tool: {name, description, parameters (JSON schema), run = function(input, call)}.
--- `run` returns a string, or {content = string, is_error = bool, images = {reference, ...}} with
--- references from den.fs.image. A provider finds them in the `images` of a tool_result block. `record = table` comes
--- back in `records`, as from den.record: den writes it at once with the result, and the model does not get it.
--- `deferred = "<group>"` keeps a tool out of the request while the model has a tool with `finds_deferred = true`, which
--- finds and calls it. The group is what belongs together, such as an MCP server. Without such a tool, the model gets it.
--- `words` and `subject` say how the calls show, for the user only. `words = {verb = "searched the web", one = "time",
--- many = "times"}` gives "Searched the web 2 times". `subject = "{query}"` shows the first line of that argument after
--- the name of the tool. With a list of templates, the first one whose arguments are all there wins.
--- `top_level = true` always shows the calls at the left edge, and no count has them. `open = true` lets the result of
--- such a call start open. The user can change `top_level` in /settings.
--- `call.id` is the tool call id; `call.parent` the id of the calling tool call, nil when the model calls.
--- `call.output(text)` streams partial output to clients.
--- `call.run(name, input)` calls another tool and returns its {content, is_error, images}; only this tool gets that,
--- not the model. Handlers of tool_call and tool_result run as for a call of the model. `call.run_all({{name, input},
--- ...})` makes several calls at the same time and returns their results in the same order. A tool that fails, is
--- blocked or is not there gives a result with is_error. Both raise "cancelled" after a cancel of the turn, and an
--- error once this call is over. They need the `tools` capability.
function den.tool(spec)
  local tool_run = spec.run
  if type(tool_run) ~= "function" then error("den.tool: run must be a function", 2) end
  local function run(input, id, parent)
    local call = { id = id, parent = parent }
    function call.output(text) host("tool.output", { id = id, text = text }) end
    function call.run_all(calls) return host("tool.run", { id = id, calls = calls }) end
    function call.run(name, args) return call.run_all({ { name = name, input = args } })[1] end
    return tool_run(input, call)
  end
  host("register", { kind = "tool", name = spec.name, description = spec.description,
    parameters = spec.parameters, deferred = spec.deferred, finds_deferred = spec.finds_deferred,
    words = spec.words, subject = spec.subject, top_level = spec.top_level, open = spec.open, handler = handler(run) })
end

--- Takes away a tool that this extension registered. No error when there is none. The model
--- no longer sees it from the next provider call.
function den.remove_tool(name) host("unregister", { name = name }) end

--- The tools that `call.run` can call now, of every extension, sorted by name: {{name, description, parameters,
--- deferred, finds_deferred}, ...}.
--- `--tools` limits them. An extension can add tools later, such as `mcp` when a server answers. Needs no capability.
function den.tools() return host("tools") end

--- The deferred tools of one group, or of all without `group`, as den.tools() gives them. It fires the event
--- deferred_tools first and waits, so an extension can still add tools. Returns a second list with the notes of the
--- handlers, such as why tools are missing. Needs no capability.
function den.deferred_tools(group)
  local found = host("deferred_tools", { group = group })
  return found.tools, found.notes
end

--- Whether the user cancelled the running turn. A tool that waits with den.sleep must ask it.
function den.cancelled() return host("cancelled") end

--- Registers a provider: {name, context_window, stream = function(request, emit), models = function()}.
--- `models` (optional) returns the models a user can pick: {{id, name, context_window}, ...}; name and
--- context_window are optional. A provider without it shows once, with its default model.
--- request = {system, messages, tools, purpose, model, level}; purpose is "turn", or "compact" for a summary
--- request; model is the choice of the user or nil; level is the thinking level: "off", "minimal", "low",
--- "medium", "high" or "xhigh".
--- `emit` sends one event: {type = "text"|"thinking"|"tool_call"|"usage"|"stop", ...}. A usage event
--- may carry `context_window`, the window of the model in use; it replaces the registered one.
function den.provider(spec)
  local stream = spec.stream
  local function run(request)
    return stream(request, function(event) host("emit", event) end)
  end
  host("register", { kind = "provider", name = spec.name, context_window = spec.context_window,
    handler = handler(run), models = spec.models and handler(spec.models) or nil })
end

--- Registers an event handler for session_start, prompt, before_turn, before_reply, steer, tool_call, tool_output,
--- tool_result, deferred_tools, before_compact, compact, branch, stop, shutdown, model or meter. session_start gets {session_id, cwd, data_dir, interactive, terminal, tools, resumed, provider, model, level, history};
--- interactive: someone drives the session, and den goes on after a turn. terminal: den owns the terminal, as in the TUI.
--- Both are false for `den -p`. tools: the names of `--tools`, nil without it. stop gets {text} after each turn, and {error} after a failed one.
--- shutdown gets {reason}: "quit", "signal" (SIGTERM) or "reload"; den waits for it a few seconds at most.
--- prompt gets {text} of each prompt before the model does; a string it returns replaces the text, and clients
--- go on showing what the user sent. It may return {text, note} too: clients show the note, such as "skill grilling".
--- With `received = true` clients show the text as a message that the extension received, not as one of the user.
--- before_turn gets {prompt, name, first_prompt, sent}: the session name, and the first prompt that the user typed in
--- this session (each can be nil). A string it returns joins the system prompt: only for text that stays the same, or
--- the prompt cache is lost. {parts = {{title, text}, ...}} does the same with several texts, which den joins with a
--- blank line; /context shows each alone, under its title. {message = text} goes to the model after this prompt and stays there in later turns.
--- `sent` lists the messages of this extension that the model still has: a compaction takes them away.
--- before_reply gets {used, limit, compact_at, sent} before each call of the model in a turn: the tokens in the
--- context, its size, and the tokens at which den compacts. {message = text, label = text} goes to the model at this
--- point. The user sees it in the transcript, under the label or the name of the extension.
--- steer gets {prompt}: a prompt that joined the running turn, for which before_turn does not run.
--- branch gets {session_id, history, records} after /tree went to another point of the session.
--- session_start and branch have `records`: what the extension wrote with den.record, oldest first. session_start has
--- `reloaded = true` after /reload.
--- A model handler gets {provider, model, level} after a change of any of them (model nil: the default).
--- A meter handler gets {used, limit}, the tokens in the context and its size, at the start of a session, after
--- each reply, and after a change of the model or the context (limit 0: not known).
--- before_compact gets {used, limit, manual, messages}: all that the model has. It may return {summary, keep}, each
--- optional: a summary in place of that of the model, and the number of the first message that stays. false waits
--- until the next reply; den ignores it for /compact (manual) and when the context is nearly full.
--- A compact handler gets {summary, messages, from, to}; a string it returns replaces the summary.
--- A tool_call handler gets {id, name, input, parent}: `parent` is there only for a call that a tool made with
--- call.run, and is the id of the call of that tool. Returning {block = "reason"} stops the call: the tool does
--- not run and the model gets an error result with the reason.
--- A tool_output handler gets {id, text} for each piece of output a tool streams; a string it returns
--- replaces the text ("" sends none). It does not run for tools of its own extension.
--- A tool_result handler gets {id, name, parent, content, is_error, images}; returning a table {content, is_error}
--- replaces the result (the log and the model see the new one). Its images stay unless the table has `images`.
--- A deferred_tools handler gets {group} when a tool asks for the deferred tools, of all groups when it is nil. It can
--- wait, register tools, and return a text that tells why some are missing.
--- `opts.preview = true` on a before_turn handler: it only returns text and changes nothing, so /context may
--- run it before the first turn.
--- `opts.block_on_error = true` on a tool_call handler: when it fails, den stops the call, as for {block = reason}. Use
--- it for a check that must not be skipped: pcall cannot catch the error of a handler that runs too long.
function den.on(event, fn, opts)
  host("register", { kind = "event", event = event, handler = handler(fn), preview = opts and opts.preview,
    block_on_error = opts and opts.block_on_error })
end

-- `value` with `id_of(fn)` in the place of each function, because JSON has no functions.
local function with_ids(value, id_of)
  if type(value) == "function" then return { ["function"] = id_of(value) } end
  if type(value) ~= "table" or value == json.null then return value end
  local copy = {}
  for key, item in pairs(value) do copy[key] = with_ids(item, id_of) end
  return copy
end

-- The id of a function of a command. In a list that it returns, each function gets an id too. den frees them when it
-- no longer needs the list.
local function command_handler(fn)
  if type(fn) ~= "function" then error("expected a function", 3) end
  return handler(function(argument)
    local value = fn(argument)
    return type(value) == "table" and with_ids(value, handler) or value
  end)
end

--- Registers a command the user runs as `/name`. A string that `fn` returns goes to the client.
--- `opts.description`: one line for the completion popup. `opts.inline = true`: the popup also completes the name
--- inside a prompt; the command does not run there, so a prompt handler must read the text.
--- `opts.argument` = {name, description, required, choices} is what follows the name: `fn` gets it as a text, "" when the
--- user gave none. `choices` is a list, or a function that returns one: each item a text or {value, description}.
--- Without `choices`, any text will do. A command that declares no argument takes none.
--- `opts.subcommands` = {{name, description, run, argument}, ...} instead: `/name <subcommand>` calls its `run`, and
--- `fn` runs when the user gave no subcommand. A name can have several words; the longest match wins.
--- den completes, checks and explains all of this.
--- `fn` and the `run` of a subcommand can return a list in place of a text: {title, rows, actions, empty}. The client
--- shows it as a menu, and `den -p` prints its rows. A row is one of den.ui.widget with an `id`, and a `group` if it has a
--- heading. An action = {key, label, run, confirm}: `key` is "enter" or "ctrl+" with a letter that den does not use.
--- Use ctrl+d to delete the row and ctrl+x to stop it. With `confirm = true`, for a delete, the user presses it twice. `run(id)`
--- gets the id of the marked row as a text. A text that it returns shows as a page. It works during a turn too. After
--- each action den runs the command again for the new rows. `empty` is the text when there are no rows.
function den.command(name, fn, opts)
  host("register", { kind = "command", name = name, handler = command_handler(fn),
    options = with_ids(opts, command_handler) })
end

--- Runs `fn()` when the user presses `key` in the TUI, also during a turn: "alt+v", "ctrl+g" or "ctrl+alt+x"
--- (a letter or a digit). A key that den uses itself never arrives. The user can give it another key in /keys:
--- `opts.action` is its name in keybindings.json, `opts.description` one line for the list.
function den.key(key, fn, opts)
  host("register", { kind = "key", name = key, handler = handler(fn), action = opts and opts.action,
    description = opts and opts.description })
end

--- Sends a prompt, as a client does: it starts a turn, or joins the running one after its tool calls.
--- Returns at once. `opts.label`: what clients show in place of a long text. `opts.note`: the title to show
--- instead when the text is an addition, such as "skill grilling"; `opts.request` is then the part that the user
--- typed. `opts.session`: the id of the session that the prompt is for; nothing happens when another one runs by now.
--- `opts.record`: a table that comes back in `records` once the prompt is in the conversation, as from den.record. den
--- writes both at once. Before it gives the records to session_start or branch, den drops such a prompt that still waits: when its
--- record is missing there, send it again. `opts.starts_turn = false`: it joins the running turn or the next one.
--- Needs the `prompt` capability.
function den.prompt(text, opts)
  opts = opts or {}
  host("prompt", { text = text, label = opts.label, note = opts.note, request = opts.request,
    session = opts.session, record = opts.record, starts_turn = opts.starts_turn })
end

den.session = {}

--- Opens a new session in place of this one, as /new does, and returns its id. Works only in a command that the user
--- runs, once. spec = {model, level, parent, record, prompt, message, label}, all optional:
--- model = "<provider>/<model>" and level: those of now without them. parent: the id of the session under which
--- /resume shows it. record: a table that session_start gets in `records` there, as from den.record.
--- prompt: the first prompt, as if the user typed it; "/skill:<name> text" runs that command. message: a text for the
--- model after the prompt, or alone; clients show it as a closed block with the title `label`.
--- den checks all of it first: after an error the old session is still open, and nothing was sent. It sends the
--- prompt when the command ended without an error. Needs the `session.open` capability.
function den.session.open(spec) return host("session.open", spec) end

--- The conversation of the open session, as the model has it now: {{role, content}, ...}, in the form of `messages` of
--- before_compact. Empty before the first prompt. Needs no capability.
function den.session.history() return host("session.history") end

--- The text of the session file at `path`, one JSON entry per line, with the `data` of each image empty: images can be
--- larger than the memory of an extension. Another den can be writing the file, so the last line can be cut. Needs `fs`.
function den.session.read(path) return host("session.read", { path = path }) end

--- The sessions of all projects in the data directory, and their trash. All need the `sessions` capability. One den at
--- a time can do this, so each can raise an error when another one does. Times are as from den.now().
den.sessions = {}

--- The groups of sessions: an original with its forks, its subagents and the sessions opened under it. {{id, used, open,
--- sessions = {{id, label, cwd, used, parent, kind}, ...}}, ...}, the one used last first. open: a den has one of them
--- open. kind: "fork", "subagent" or nil.
function den.sessions.groups() return host("sessions.groups") end

--- Moves whole groups to the trash, by their ids. One that is open, or was used since the time `unused_since`, stays.
--- Returns {done = {id, ...}, kept = {[id] = reason}}.
function den.sessions.trash(ids, unused_since)
  return host("sessions.trash", { ids = ids, unused_since = unused_since })
end

--- The groups in the trash, the newest first: as from den.sessions.groups, with `trashed`, the time of the move, and
--- without `open`. Their ids are others than before.
function den.sessions.trashed() return host("sessions.trashed") end

--- Puts a group of the trash back. It counts as used now. Never overwrites: raises an error, and nothing moved.
function den.sessions.restore(id) host("sessions.restore", { id = id }) end

--- ⚠ Deletes groups of the trash for good. One that came there or changed since the time `unused_since` stays, and so
--- does one that a program has open. Returns the same as den.sessions.trash.
function den.sessions.delete(ids, unused_since)
  return host("sessions.delete", { ids = ids, unused_since = unused_since })
end

den.ui = {}

--- Shows a status item. A later call with the same id replaces the item; text
--- nil removes it. It stands at the bottom of the sidebar, or in the last line of a narrow screen.
--- `opts.position`: "left" (default) or "right" in that line. `opts.color`: the color of the text, a name
--- (accent, good, warning, bad, info, dim), which follows the theme of the user, or "#rrggbb".
--- Needs no capability.
function den.ui.status(id, text, opts)
  opts = opts or {}
  host("ui.status", { id = id, text = text, position = opts.position, color = opts.color })
end

--- Shows a widget: a titled block of rows, which the client places and draws at any width. A later call with
--- the same id replaces it, and nil removes it; ids of other extensions do not clash. With no rows it does not
--- show, but /widgets lists it, so an extension registers its widget in session_start.
--- widget = {title, count, summary, color, replaces, rows}: `count` stands beside the title, `summary` is the
--- short text for a narrow screen (without it: title and count), `color` colors both. `replaces` is the id of
--- the status item with the same data ("meter": the context use), which hides while the widget shows.
--- A row = {mark, label, values, color, cut, since} or {bar, values, color}: `mark` is one sign in `color`;
--- `values` stand at the right end, each a text or {text, color}; `cut = "start"` keeps the end of a long label,
--- such as a path; `since` (a time of den.now()) shows the time that passed; `bar` is 0 to 1. At most 50 rows.
--- Colors are names or "#rrggbb", as in den.ui.status. Needs no capability.
function den.ui.widget(id, widget) host("ui.widget", { id = id, widget = widget }) end

--- Tells the user what this extension loaded: `kind` is a word such as "skills", `names` a list, each a
--- string or {name, from}: `from` is the directory or file it comes from. The client shows it when a new session starts and after /reload, so call it in session_start. A later call with the
--- same kind replaces the names of this extension; nil or an empty list removes them. Needs no capability.
function den.ui.loaded(kind, names) host("ui.loaded", { kind = kind, names = names }) end

--- Tells den that the list of the command `name` of this extension changed, such as when a job ended. When the user has
--- it open, den runs the command again. Needs no capability.
function den.ui.list_changed(name) host("ui.list_changed", { command = name }) end

--- Puts text at the cursor of the text field that has the focus: the input, or that of a form. `opts.image`: the path
--- of the image that the text stands for, such as "[Image #1] ". An answer of a form then has the image. To a prompt,
--- your `prompt` handler adds it. Needs no capability.
function den.ui.insert(text, opts) host("ui.insert", { text = text, image = opts and opts.image }) end

--- Whether the client can show a form. Ask it before you register a tool that needs one. Works while the extension
--- loads, and stays the same while den runs. `opts.background = true` asks for forms in the background.
--- Needs no capability.
function den.ui.shows_forms(opts) return host("ui.shows_forms", { background = opts and opts.background }) end

--- Asks the user and waits for the end of the form. Raises when the client cannot show forms.
--- form = {title, questions = {{id, label, prompt, multiple, options = {{value, label, description, recommended,
--- preview = {text, image}}, ...}}, ...}}. Required: id, prompt, options and value. preview: what the user sees beside
--- the option. Its image is the path of a file and needs `fs`; its text is required, for where no image can show.
--- Returns {action, answers, clarify, closed, reason}. action: "submit", "decline" (go on without an answer) or
--- "cancel", which also stops the turn. closed: den closed the form, not the user. reason, only with closed:
--- "cancelled" (the turn was cancelled), "reload", "session" (another session, or another point of /tree) or "exit".
--- answers, only for "submit", has for each question that
--- the user answered, by its id: {values, own, note, option_notes}. values: the chosen options, a list that can be
--- empty. own: the user's own words; own, note and each option note are {text, images = {{path, mark}, ...}}. mark:
--- the part of the text that stands for the image, if any. clarify: the user wants an explanation first. Never ask
--- for a secret. In session_start, call it inside den.task.
--- With `opts.background`, a function, it returns at once, and den calls the function with the result when the form is
--- over. No turn waits for such a form, so "cancel" stops none, and a cancelled turn leaves the form open.
--- Without an image, it needs no capability.
function den.ui.form(form, opts)
  local on_end = opts and opts.background
  if on_end == nil then return host("ui.form", { form = form }) end
  if type(on_end) ~= "function" then error("den.ui.form: background must be a function", 2) end
  local id
  id = handler(function(result)
    handlers[id] = nil
    on_end(result)
  end)
  host("ui.form", { form = form, on_end = id })
end

--- Shows the user the PNG, JPEG, GIF or WebP file at `path`, at this place of the conversation. Returns the absolute
--- path. The model gets nothing of it. `text` says in one line what the image shows; a client without images shows it
--- with the path. The session file has the path only, so the image goes when the file goes. Raises when the file is
--- missing, no image or larger than 50 MB. Needs `fs`.
function den.ui.image(path, text) return host("ui.image", { path = path, text = text }) end

--- Changes parts of the look of the TUI. Each section of `style` replaces the same section of earlier calls:
--- prompt = {background, color} (the band of each sent prompt), code = {color} (the text of code blocks),
--- reply = {time, color} (the line with time and duration after each turn; time = false hides it),
--- tool = {background, color} (the band of each tool group and its summary).
--- Colors are names or "#rrggbb", as in den.ui.status. They win over the theme of the user. Needs no capability.
function den.ui.style(style)
  host("ui.style", { style = style })
end

--- Reads a file as text: all of it, or with `opts.max_bytes` only its start. That never cuts a character. Needs the
--- `fs` capability.
function den.fs.read(path, opts) return host("fs.read", { path = path, max_bytes = opts and opts.max_bytes }) end

--- Writes text to a file: creates parent directories, replaces an existing file. Needs `fs`.
function den.fs.write(path, content) return host("fs.write", { path = path, content = content }) end

--- Writes text to a temp file that only the user can read, and returns its path. The same name replaces the
--- file. den deletes it at /reload and at its exit, after it killed the processes. Needs `fs`.
function den.fs.temp(name, content) return host("fs.temp", { name = name, content = content }) end

--- The entries of a directory, sorted by name: {{name, type = "dir"|"file"}, ...}. A link counts as
--- what it points to. Needs `fs`.
function den.fs.list(path) return host("fs.list", { path = path }) end

--- Takes a copy of the PNG, JPEG, GIF or WebP image at `path`, scaled down when model
--- APIs would refuse its size. Returns {id, media_type, width, height}, or nil when the file is missing or no
--- image. A tool returns such references in `images`. Needs `fs`.
function den.fs.image(path) return host("fs.image", { path = path }) end

---------------------------------------------------------------- den.proc
-- Needs the `proc` capability. A cancel from the client kills the processes
-- of the running turn.
local Proc = {}
Proc.__index = Proc

--- Next output event; waits for one. {stream = "stdout"|"stderr", data = text},
--- or at the end {exit = code, killed = bool, timed_out = bool}, repeated on later reads.
function Proc:read() return host("proc.read", { id = self.id }) end
--- Writes text to stdin. stdin stays open until close_stdin.
function Proc:write(data) return host("proc.write", { id = self.id, data = data }) end
function Proc:close_stdin() return host("proc.close_stdin", { id = self.id }) end
--- Kills the process and its children; returns when it exited.
function Proc:kill() return host("proc.kill", { id = self.id }) end
--- Waits for the exit and returns {exit, killed, timed_out}. Unread output is kept for read.
function Proc:wait() return host("proc.wait", { id = self.id }) end
--- Reads to the end; returns stdout, stderr and the exit event.
function Proc:collect()
  local out, err = {}, {}
  while true do
    local event = self:read()
    if event.exit ~= nil then return table.concat(out), table.concat(err), event end
    local into = event.stream == "stdout" and out or err
    into[#into + 1] = event.data
  end
end

--- Starts a process without a shell: {cmd, args = {...}, cwd, env = {NAME = value or den.json.null},
--- timeout = ms, lines = bool, background = bool}. With `lines`, each event is one line without its line end.
--- A cancel does not kill a `background` process; /reload and the exit of den do.
--- Returns a process: p.id, p.pid, p:read(), p:write(text), p:close_stdin(), p:kill(), p:wait(), p:collect().
function den.proc.spawn(spec)
  return setmetatable(host("proc.spawn", spec), Proc)
end

--- Full path of an executable on PATH, or nil.
function den.proc.which(cmd) return host("proc.which", { cmd = cmd }) end

--- The operating system: "linux", "macos", "windows", ...
function den.platform() return host("platform") end

--- The path of the running den binary, to start another den.
function den.executable() return host("executable") end

--- The absolute working directory of the session.
function den.cwd() return host("cwd") end

--- Today's local date as YYYY-MM-DD.
function den.date() return host("date") end

--- Milliseconds since the Unix epoch.
function den.now() return host("now") end

--- Writes the table `data` into the session file, for this extension only: not the model, not the screen. It comes
--- back in `records` of the next session_start of this session (a restart, /reload, /resume, /fork) and of branch.
--- Write only what changed. Never write a secret. Needs no capability.
function den.record(data) host("record", { data = data }) end

--- Names the session, unless it has a name: one that the user typed always stays. Returns whether it did.
--- `opts.session`: the id of the session that the name is for; nothing happens when another one runs by now.
--- Needs no capability.
function den.name(text, opts) return host("name", { text = text, session = opts and opts.session }) end

--- Waits `ms` milliseconds; other tasks run meanwhile. Needs no capability.
function den.sleep(ms) host("sleep", { ms = ms }) end

--- Runs `fn` on its own; returns at once. It goes on after the caller returned, until /reload or the
--- exit of den. An error in it shows as an error message. Needs no capability.
function den.task(fn)
  local id
  id = handler(function()
    handlers[id] = nil
    fn()
  end)
  host("task", { handler = id })
end

--- Reads an environment variable, or nil. Without a name: a table of every variable, the
--- data dir's .env included. Needs the `env` capability.
function den.env(name) return host("env", { name = name }) end

--- The value of an option that `settings` of extension.json declares: {"<key>": {type, label, description,
--- default, choices, from, min, max}} with type "bool", "text", "number", "choice", "model" ("<provider>/<model>",
--- or "last" for no choice), "list" (the names that are off), "numbers" ({[name] = number}) or
--- "secret" (a key or a token: a text in auth.json, "" when not set).
--- The user changes it in /settings, which reloads the extensions. Works while the extension loads. Needs no capability.
--- With `declaration`, a table of those fields, it declares the option first: for one that is known only at the
--- load. That works only while the extension loads, once for each key. With only `choices`, it gives the names for a
--- "list" or "numbers" that extension.json declares.
function den.setting(key, declaration) return host("setting", { key = key, declare = declaration }) end

--- The secrets of every extension: {["<extension>.<key>"] = value}. Needs the `secrets` capability.
function den.secrets() return host("secrets") end

--- Sends an HTTP request: {method = "GET", url, headers = {}, body, timeout = ms}.
--- A table body is sent as JSON. Returns {status, body}; any status is a result.
--- Raises on a network failure or the timeout (default 30000). Needs `http`.
den.http = setmetatable({}, { __call = function(_, request) return host("http", request) end })

local Response = {}
Response.__index = Response
--- Next body chunk as a string (UTF-8, never split inside a character); nil at the end.
--- Raises on a network error, the timeout or a cancel.
function Response:read() return host("http.read", { id = self.id }) end
--- Aborts the request and closes the socket. Safe to call twice.
function Response:close() host("http.close", { id = self.id }) end

--- Opens a streaming request: {method = "GET", url, headers = {}, body, timeout = ms (whole request)}.
--- In place of timeout, idle_timeout = ms ends the request when no data comes for that long. Use it for a reply of a model.
--- In a body, a JSON string "den-image:<id>" (or a data URL that ends in ";base64,den-image:<id>")
--- becomes the base64 bytes of that image.
--- Returns after the response headers: {status, headers = {name = value, lower case}, read, close}.
--- Raises on a network failure or the timeout (default 30000). A cancel closes it. Needs `http`.
function den.http.open(request)
  return setmetatable(host("http.open", request), Response)
end

local Request = {}
Request.__index = Request
--- Sends the status line and headers: {status = 200, headers = {}}.
function Request:respond(head) host("http.respond", { id = self.id, status = head and head.status, headers = head and head.headers }) end
--- Sends one body chunk and waits for the socket to drain. Raises when the client disconnected.
function Request:write(text) host("http.write", { id = self.id, text = text }) end
--- Ends the response.
function Request:finish() host("http.finish", { id = self.id }) end

--- Starts a loopback server on 127.0.0.1, a free port and a random 256-bit path prefix:
--- `den.http.serve({handler = function(req) ... end})` returns {url, close}. `url` is
--- "http://127.0.0.1:<port>/<prefix>" without a trailing slash. Each request under the prefix runs
--- `handler(req)` as a new task; req has method, path (after the prefix), query (raw, no "?"), headers
--- (lower case), body, and the methods respond({status, headers}), write(text), finish().
--- Other paths and any request with an Origin header get 404 and never reach Lua. If the handler
--- returns without finish the core ends the response; an error or return before respond gives 500.
--- `server:close()` stops listening and drops open connections; the core closes it at its end.
--- A cancel closes the connections of the running turn. Needs `http.serve`.
function den.http.serve(spec)
  if type(spec) ~= "table" then error("den.http.serve: expected a table", 2) end
  local id = handler(function(req) return spec.handler(setmetatable(req, Request)) end)
  local server = host("http.serve", { handler = id })
  server.close = function(self)
    -- A closed server gets no more requests. Without this its handler, and all
    -- that the handler refers to, stays in memory until den exits.
    handlers[id] = nil
    host("http.server_close", { id = self.id })
  end
  return server
end

---------------------------------------------------------------- modules
-- The text of every module comes with the load, so `require` reads no file and needs no capability.
local extension, sources = nil, {}
local shared = {} -- by module that comes from lib/ of the collection: true
local loaded = {} -- by module: {value}
local loading = {} -- by module that runs now: its task
local needs = {} -- by module that runs now: the module that it requires
local running = setmetatable({}, { __mode = "k" }) -- by task: the module that it runs

local function check_cycle(name)
  local path, at = { name }, needs[name]
  while at do
    path[#path + 1] = at
    if at == name then error("modules load each other: " .. table.concat(path, " -> "), 0) end
    at = needs[at]
  end
end

local function run_module(name)
  check_cycle(name)
  -- A host function in a module lets other tasks run, and one of them can need the same module.
  -- A task that spent its budget is dead and never finishes its module.
  while loading[name] and coroutine.status(loading[name]) ~= "dead" do den.sleep(1) end
  if loaded[name] then return end
  local file = name:gsub("%.", "/") .. ".lua"
  if name:sub(1, 4) ~= "den." then file = (shared[name] and "lib" or extension) .. "/" .. file end
  local chunk, problem = raw_load(sources[name], "@" .. file, "t")
  if not chunk then error(problem, 0) end
  local task = coroutine.running()
  local outer = running[task]
  loading[name], running[task] = task, name
  local ok, value = pcall(chunk, name)
  loading[name], running[task] = nil, outer
  if not ok then error(value, 0) end
  loaded[name] = { value = value == nil or value }
end

--- Loads a module of this extension and returns its value: "text.cut" is text/cut.lua beside init.lua, else
--- text/cut.lua in lib/ of the collection. It runs once per extension, with the capabilities of the extension.
--- den reads the files at the load and at /reload.
--- "den.<name>" is a module that den ships for every extension, such as "den.paths"; an extension cannot
--- replace one. Needs no capability.
function require(name)
  if loaded[name] then return loaded[name].value end
  if not sources[name] then
    name = tostring(name)
    if name:sub(1, 4) == "den." then error('this den has no module "' .. name .. '"; update den', 2) end
    error('no module "' .. name .. '" in this extension when it loaded, or in lib/ of a collection whose '
      .. 'collection.json names it ("a.b" is the file a/b.lua)', 2)
  end
  local from = running[coroutine.running()]
  if from then needs[from] = name end
  local ok, problem = pcall(run_module, name)
  if from then needs[from] = nil end
  if not ok then error(problem, 0) end
  return loaded[name].value
end

-- Entry point of every task the core starts: load the extension, call a handler, or free some. The shim keeps
-- it out of the globals, where an extension could replace it.
return function(input)
  local msg = json.decode(input)
  local ok, value = pcall(function()
    if msg.op == "load" then
      extension, sources, shared = msg.name, msg.modules, msg.shared
      local chunk, err = raw_load(msg.source, "@" .. msg.name, "t")
      if not chunk then error(err, 0) end
      return chunk()
    end
    if msg.op == "release" then
      for _, id in ipairs(msg.handlers) do handlers[id] = nil end
      return
    end
    local fn = handlers[msg.handler]
    if not fn then error("unknown handler " .. tostring(msg.handler), 0) end
    local args = msg.args or {}
    for i = 1, #args do
      if args[i] == json.null then args[i] = nil end
    end
    return fn(table.unpack(args, 1, #args))
  end)
  if ok then return json.encode({ value = value }) end
  return json.encode({ error = tostring(value) })
end
