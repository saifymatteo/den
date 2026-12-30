-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- Provider `claude-code`: uses the Claude subscription through `claude -p`,
-- with Claude Code acting only as the model (ADR 0002). den keeps the history
-- and runs the tools. Each request starts one `claude` process:
-- 1. den's tools reach the model through an inert SDK MCP server named "den",
--    served over the same stdin and stdout as `control_request` lines.
-- 2. The history goes to stdin as zero-turn lines (`shouldQuery: false`); the
--    last user line starts the one real model call.
-- 3. A tool call is refused by `--permission-mode dontAsk`; den maps the
--    `tool_use` block to a den tool call and drops the denial.
-- 4. Claude Code reaches the API through a loopback relay (ADR 0003, ported
--    from pi-claude-code src/turn-relay.ts): one `POST /v1/messages` per turn
--    is rewritten (den's own user content, stable native system messages, cache
--    breakpoints), forwarded to the upstream, streamed back, and parsed into
--    den events. Auth headers pass through in memory and are never logged.
-- 5. Tool schemas are normalised before they reach Claude Code (transcript.ts
--    normalizeInputSchema), and the model's own signed thinking is replayed
--    while den's assistant message still matches it (transcript.ts carrier).
-- Settings: `den --model <name>` picks the model; DEN_CLAUDE_BIN names the
-- `claude` executable (default: `claude` on PATH); DEN_CLAUDE_UPSTREAM the
-- upstream (https, or http on loopback; default https://api.anthropic.com);
-- DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 allows overage billing;
-- DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS is the time without output after which a running turn counts as hung;
-- DEN_CLAUDE_CONFIG_DIR sets CLAUDE_CONFIG_DIR for the child.
-- Setup checks (ADR 0003, ported from src/claude-cli.ts, src/index.ts): `claude auth
-- status` runs before the first spawn (a good result is cached for 60 s);
-- /claude-code-status.

local json = den.json
local sse = require("den.sse")
local claude = require("claude_messages")
local billing = require("billing")
local cli = require("cli")
local rewrite = require("rewrite")
local session = require("session")
local tools = require("tools")
local usage_view = require("usage")
local wire = require("wire")
local prefix, clone, canonical_json = wire.prefix, wire.clone, wire.canonical_json

-- The line as Claude Code gets it: without images, whose marker it could not decode. The relay
-- puts den's own content, with the images, into the request (restore_user_content).
local function without_images(line)
  if line.type ~= "user" then return line end
  local copy = clone(line)
  for _, block in ipairs(copy.message.content) do
    if block.type == "tool_result" and type(block.content) == "table" then block.content = block.content[1].text end
  end
  return copy
end

-- The JSON-RPC reply of the inert MCP server to one message from Claude Code.
local function mcp_reply(message, tools)
  local result
  if message.method == "initialize" then
    result = { protocolVersion = message.params and message.params.protocolVersion or "2025-06-18",
      capabilities = { tools = {} }, serverInfo = { name = "den", version = "1" } }
  elseif message.method == "tools/list" then
    local list = json.decode("[]")
    for i, tool in ipairs(tools) do
      list[i] = { name = tool.name, description = tool.description,
        inputSchema = tool.parameters or { type = "object" } }
    end
    result = { tools = list }
  elseif message.method == "tools/call" then
    -- Not reached: dontAsk refuses the call before the server sees it.
    result = { content = { { type = "text", text = "den runs its tools itself" } }, isError = true }
  elseif message.id == nil then
    return { jsonrpc = "2.0", result = {}, id = 0 }
  else
    return { jsonrpc = "2.0", id = message.id, error = { code = -32601, message = "unknown method " .. tostring(message.method) } }
  end
  return { jsonrpc = "2.0", id = message.id, result = result }
end

-- The upstream: https, or http on loopback; no user, password, query or fragment.
local function upstream_url()
  local url = den.env("DEN_CLAUDE_UPSTREAM")
  if not url or url == "" then url = "https://api.anthropic.com" end
  local scheme, authority, rest = url:match("^(%a[%w+.-]*)://([^/?#]*)(.*)$")
  local host = authority and authority:match("^%[([^%]]*)%]") or (authority and authority:match("^([^:]*)"))
  local loopback = host == "127.0.0.1" or host == "::1" or host == "localhost"
  if not scheme or authority == "" or authority:find("@", 1, true) or rest:find("[?#]")
    or not (scheme == "https" or (scheme == "http" and loopback)) then
    error("claude-code: DEN_CLAUDE_UPSTREAM must be https, or http on loopback, without user, password, query or fragment", 0)
  end
  return scheme .. "://" .. authority .. rest:gsub("/+$", "")
end

-- The text of the `error` of an upstream error event.
local function stream_error(err)
  local parts = {}
  if err.type then parts[#parts + 1] = err.type end
  if err.message then parts[#parts + 1] = err.message end
  return #parts > 0 and table.concat(parts, ": ") or "unknown stream error"
end

local stripped_request = { host = true, connection = true, ["content-length"] = true, ["transfer-encoding"] = true,
  ["proxy-authorization"] = true, ["proxy-connection"] = true, ["accept-encoding"] = true }
local stripped_response = { connection = true, ["transfer-encoding"] = true, server = true, date = true,
  ["content-length"] = true }

-- Starts the loopback relay of one worker (turn-relay.ts TurnRelay). It stays up
-- between turns; begin_turn arms it for one turn. Each turn it forwards one
-- POST /v1/messages and streams the reply back.
local function start_relay(upstream)
  local relay = { used = false, denied = 0, active = 0, error_body = "" }
  local function handle(req)
    if req.method ~= "POST" or req.path ~= "/v1/messages" then
      req:respond({ status = 404 })
      return
    end
    if relay.used then
      relay.denied = relay.denied + 1
      req:respond({ status = 400, headers = { ["content-type"] = "application/json" } })
      req:write(json.encode({ type = "error",
        error = { type = "invalid_request_error", message = "DEN_CLAUDE_CODE_TURN_RELAY_CONSUMED" } }))
      return
    end
    relay.used = true
    relay.active = relay.active + 1
    local res
    local ok, err = pcall(function()
      local rewrote, rewritten = pcall(relay.rewrite, req.body)
      if not rewrote then
        relay.rewrite_error = tostring(rewritten)
        req:respond({ status = 502 })
        return
      end
      local headers = {}
      for name, value in pairs(req.headers) do
        if not stripped_request[name] then headers[name] = value end
      end
      headers["accept-encoding"] = "identity"
      if relay.plan then
        -- turn-relay.ts: the beta joins Claude Code's own list, once.
        local seen, merged = {}, {}
        for item in (headers["anthropic-beta"] or ""):gmatch("[^,]+") do
          local beta = item:gsub("^%s+", ""):gsub("%s+$", "")
          if beta ~= "" and not seen[beta] then seen[beta], merged[#merged + 1] = true, beta end
        end
        if not seen[tools.change_beta] then merged[#merged + 1] = tools.change_beta end
        headers["anthropic-beta"] = table.concat(merged, ",")
      end
      local url = upstream .. "/v1/messages" .. (req.query ~= "" and "?" .. req.query or "")
      res = den.http.open({ method = "POST", url = url, headers = headers, body = rewritten, timeout = 180000 })
      relay.status = res.status
      local out = {}
      for name, value in pairs(res.headers) do
        if not stripped_response[name] then out[name] = value end
      end
      req:respond({ status = res.status, headers = out })
      while true do
        local chunk = res:read()
        if chunk == nil then break end
        relay.pulse.count = relay.pulse.count + 1
        if res.status == 200 then
          for _, data in ipairs(relay.read_events(chunk)) do
            if data ~= "[DONE]" then relay.take(json.decode(data)) end
          end
        elseif #relay.error_body < 65536 then
          relay.error_body = (relay.error_body .. chunk):sub(1, 65536)
        end
        req:write(chunk)
      end
    end)
    if res then pcall(res.close, res) end
    if not ok then
      relay.failure = tostring(err):sub(1, 500)
      relay.upstream_failed = relay.status == nil
      if relay.status == nil then pcall(req.respond, req, { status = 502 }) end
    end
    relay.active = relay.active - 1
  end
  -- One event of the reply. A tool input that is not JSON ends the turn.
  function relay.take(event)
    relay.capture.apply(event)
    if relay.capture.bad_input then error(relay.capture.bad_input, 0) end
    relay.on_event(event)
  end
  relay.server = den.http.serve({ handler = handle })
  function relay:error_text()
    if self.capture.error then return stream_error(self.capture.error) end
    local ok, payload = pcall(json.decode, self.error_body)
    local message = ok and type(payload) == "table" and type(payload.error) == "table" and payload.error.message
    return type(message) == "string" and message or ""
  end
  -- Arms the relay for one turn (turn-relay.ts beginTurn).
  function relay:begin_turn(on_event, rewrite_body, plan, pulse)
    self.pulse = pulse
    self.used, self.denied, self.error_body = false, 0, ""
    self.status, self.failure, self.rewrite_error, self.upstream_failed = nil, nil, nil, nil
    self.read_events, self.capture = sse.reader(), claude.capture()
    self.on_event = on_event
    self.rewrite, self.plan = rewrite_body, plan
  end
  function relay:close()
    pcall(self.server.close, self.server)
  end
  return relay
end

-- Process reuse (ADR 0003, ported from pi-claude-code src/claude-cli.ts). One
-- worker is one `claude` process with its relay. A request that exactly
-- continues the history a worker has seen sends only its last user line; any
-- other request replays on a fresh worker.
local max_workers = 2
local function max_age_ms()
  return tonumber(den.env("DEN_CLAUDE_CODE_MAX_AGE_MS")) or 5 * 60 * 1000
end

-- A turn whose `claude` gives no output for this long hangs. It is above the timeout of the upstream request
-- (180 s), so a slow API ends with its own error first.
local function idle_timeout_ms()
  return tonumber(den.env("DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS")) or 4 * 60 * 1000
end

-- Kills `proc` when the turn it runs gives no output. Returns the pulse of the turn: each output adds to
-- `count`, the end of the turn sets `over`, and `hung` tells that the process was killed. The task checks
-- once per limit, so it stops a hung process after one to two limits. It outlives the turn, so it must not
-- hold on to more than these two values.
local function watch_turn(proc)
  local pulse = { count = 0 }
  local limit = idle_timeout_ms()
  den.task(function()
    local seen
    repeat
      seen = pulse.count
      den.sleep(limit)
      if pulse.over then return end
    until pulse.count == seen
    pulse.hung = true
    pcall(proc.kill, proc)
  end)
  return pulse
end

-- FNV-1a style, 64 bits, eight bytes at a time. A cache key in memory, not a security tool.
local function digest(h, text)
  local n, i = #text, 1
  while i + 7 <= n do
    h = (h ~ string.unpack("<i8", text, i)) * 0x100000001b3
    i = i + 8
  end
  while i <= n do
    h = (h ~ text:byte(i)) * 0x100000001b3
    i = i + 1
  end
  return (h ~ n) * 0x100000001b3
end
local digest_seed = 0xcbf29ce484222325

-- The hash after each line: hashes[i] covers lines 1..i.
local function history_hashes(lines)
  local hashes, h = { [0] = digest_seed }, digest_seed
  for i, line in ipairs(lines) do
    h = digest(h, canonical_json(line))
    hashes[i] = h
  end
  return hashes
end

local function new_uuid()
  local r = function(n) return math.random(0, n) end
  return string.format("%08x-%04x-4%03x-%04x-%06x%06x", r(0xffffffff), r(0xffff), r(0xfff),
    0x8000 | r(0x3fff), r(0xffffff), r(0xffffff))
end

local workers = {} -- session id -> idle or busy worker

-- Closes a worker. A graceful close ends stdin and waits for the exit, as claude does at the end of its input;
-- one that hangs is killed after 10 s.
local function close_worker(w, graceful)
  for id, other in pairs(workers) do
    if other == w then workers[id] = nil end
  end
  if graceful then
    local proc, limit = w.proc, math.min(idle_timeout_ms(), 10000)
    pcall(proc.close_stdin, proc)
    den.task(function()
      den.sleep(limit)
      pcall(proc.kill, proc)
    end)
    pcall(proc.wait, proc)
  end
  pcall(w.proc.kill, w.proc)
  pcall(w.relay.close, w.relay)
end

local function expire_workers()
  local now = den.now()
  for _, w in pairs(workers) do
    if not w.busy and now - w.started >= max_age_ms() then close_worker(w, true) end
  end
end

local function spawn_worker(request, upstream, fingerprint)
  local env = cli.environment()
  local path = cli.path()
  if not path then error("claude-code: " .. cli.install_hint, 0) end
  cli.check_login(path, env)
  -- The prompt holds AGENTS.md and private memories. `claude` may read both files late, so they stay until
  -- den closes; the next launch replaces them.
  local prompt_file = den.fs.temp("claude-system.txt", request.system or "")
  local settings_file = den.fs.temp("claude-settings.json",
    json.encode({ env = { CLAUDE_CODE_EXTRA_BODY = json.encode(request.extra_body) } }))
  local relay = start_relay(upstream)
  local args = { "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
    "--include-partial-messages", "--tools", "", "--system-prompt-file", prompt_file,
    "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--max-turns", "1",
    "--permission-mode", "dontAsk", "--no-session-persistence",
    "--settings", settings_file,
    "--mcp-config", '{"mcpServers":{"den":{"type":"sdk","name":"den"}}}' }
  if request.model then
    table.insert(args, 2, "--model")
    table.insert(args, 3, request.model)
  end
  env.ANTHROPIC_BASE_URL = relay.server.url
  local cmd, argv = cli.launch(path, args)
  local ok, proc = pcall(den.proc.spawn, { cmd = cmd, args = argv, env = env, lines = true })
  if not ok then
    relay:close()
    error(proc, 0)
  end
  return { proc = proc, relay = relay, fingerprint = fingerprint, started = den.now(), last_used = den.now(),
    busy = false, initialized = false, tools = request.tools, stderr = {} }
end

-- Hash of everything that must match for a launch to be reusable.
local function launch_fingerprint(request, upstream)
  local bin = den.env("DEN_CLAUDE_BIN") or "claude"
  local env = cli.environment()
  return digest(digest_seed, canonical_json({ bin = bin, cwd = den.cwd(), env = env, model = request.model or json.null,
    system = request.system or "", tools = request.tools or {}, extra_body = den.env("CLAUDE_CODE_EXTRA_BODY") or "",
    -- The thinking settings live in the launch's --settings file, so a level change needs a new process.
    thinking = request.extra_body.thinking, output_config = request.extra_body.output_config or json.null,
    upstream = upstream }))
end

-- A worker is reusable when its seen history is exactly the request's history
-- minus the last user line.
local function can_continue(w, hashes, last_user)
  return w.seen_count == last_user - 1 and w.seen_hash == hashes[last_user - 1]
end

local function acquire(session, request, upstream, fingerprint, hashes, last_user)
  expire_workers()
  local cached = workers[session]
  if cached and not cached.busy then
    if cached.fingerprint == fingerprint and can_continue(cached, hashes, last_user) then
      cached.busy = true
      return cached, true, true
    end
    close_worker(cached, true)
  end
  local retain = session ~= "" and workers[session] == nil
  if retain then
    local count = 0
    for _ in pairs(workers) do count = count + 1 end
    while count >= max_workers do
      local victim
      for _, w in pairs(workers) do
        if not w.busy and (not victim or w.last_used < victim.last_used) then victim = w end
      end
      if not victim then break end
      close_worker(victim, true)
      count = count - 1
    end
    retain = count < max_workers
  end
  local w = spawn_worker(request, upstream, fingerprint)
  w.busy = true
  if retain then workers[session] = w end
  return w, false, retain
end

den.on("model", function(e)
  if e.provider ~= "claude-code" then
    session.leave()
    usage_view.hide()
  else
    usage_view.show_last()
  end
end)

-- Runs one request on a worker. Returns { tool_calls, text } for the commit.
local function run_turn(w, request, lines, natives, last_user, continuation, emit, plan)
  local relay = w.relay
  local stop, tool_calls, reply_text, streamed_thinking = nil, 0, "", ""
  local relay_usage, native
  w.output = false
  w.stderr = {}
  w.pulse = watch_turn(w.proc)
  local function out(e)
    w.output = true
    if e.type == "text" then reply_text = reply_text .. e.text end
    if e.type == "thinking" then streamed_thinking = streamed_thinking .. e.text end
    emit(e)
  end
  local function on_stream(event)
    local delta = claude.delta(event)
    if delta then out(delta) end
  end
  local function rewrite_body(body)
    local changed, system_messages = rewrite.request(body,
      { lines = lines, natives = natives, plan = plan, system_messages = session.system_messages() })
    session.keep_system_messages(system_messages)
    return changed
  end
  relay:begin_turn(on_stream, rewrite_body, plan, w.pulse)
  local proc, stderr = w.proc, w.stderr
  local function send(value) proc:write(json.encode(value) .. "\n") end
  local function fail(message)
    pcall(proc.kill, proc)
    error("claude-code: " .. message, 0)
  end

  -- Reads stdout to the result of the line with this uuid; answers control
  -- requests and passes the other lines to on_line. A result that names other
  -- messages is late output of an earlier turn and is skipped.
  local function pump(uuid, on_line)
    while true do
      local event = proc:read()
      w.pulse.count = w.pulse.count + 1
      if event.exit ~= nil then
        if event.killed and not w.pulse.hung then
          w.cancelled = true
          error("claude-code: cancelled", 0)
        end
        if relay.rewrite_error then error("claude-code: " .. relay.rewrite_error, 0) end
        local detail = cli.tail(table.concat(stderr, "\n"))
        error("claude-code: claude exited with code " .. event.exit .. " before its reply"
          .. (detail ~= "" and ": " .. detail or ""), 0)
      end
      if event.stream == "stderr" then
        stderr[#stderr + 1] = event.data
      elseif event.data ~= "" then
        local ok, line = pcall(json.decode, event.data)
        if not ok then
          stderr[#stderr + 1] = event.data
        elseif line.type == "result" then
          local ids = line.user_message_uuids
          local other = type(ids) == "table" and #ids > 0
          if other then
            for _, id in ipairs(ids) do
              if id == uuid then other = false end
            end
          end
          if not other then return line end
        elseif line.type == "control_request" then
          local response = {}
          if line.request.subtype == "mcp_message" then
            response.mcp_response = mcp_reply(line.request.message, w.tools)
          end
          send({ type = "control_response",
            response = { subtype = "success", request_id = line.request_id, response = response } })
        elseif on_line then
          on_line(line)
        end
      end
    end
  end

  if not continuation then
    if not w.initialized then
      send({ type = "control_request", request_id = "init1",
        request = { subtype = "initialize", sdkMcpServers = { "den" } } })
      w.initialized = true
    end
    for i = 1, last_user - 1 do
      local line = lines[i]
      if line.type == "user" then
        line.shouldQuery = false
        line.uuid = new_uuid()
      end
      send(without_images(line))
      if line.type == "user" then pump(line.uuid) end
    end
  end
  local last = lines[last_user]
  last.uuid = new_uuid()
  send(without_images(last))

  local rate_limit
  local result = pump(last.uuid, function(line)
    if relay.used then
      -- The relay reads the reply from the upstream stream; stdout only
      -- tells about rate limits.
      if line.type == "rate_limit_event" then rate_limit = line.rate_limit_info end
    elseif line.type == "stream_event" then
      local e = line.event
      on_stream(e)
      if e.type == "message_delta" then stop = e.delta.stop_reason or stop end
    elseif line.type == "assistant" then
      if line.error == "authentication_failed" then
        fail("Claude Code is not logged in. Run `claude auth login`.")
      elseif line.error then
        local text = line.message and line.message.content and line.message.content[1]
        fail(line.error .. (text and text.text and ": " .. text.text or ""))
      end
      for _, block in ipairs(line.message.content or {}) do
        if block.type == "tool_use" then
          tool_calls = tool_calls + 1
          local name = block.name:sub(1, #prefix) == prefix and block.name:sub(#prefix + 1) or block.name
          out({ type = "tool_call", id = block.id, name = name, input = block.input })
        end
      end
    elseif line.type == "rate_limit_event" then
      rate_limit = line.rate_limit_info
    end
  end)
  -- Let the relay task finish its last read.
  for _ = 1, 500 do
    if relay.active == 0 then break end
    den.sleep(10)
  end

  if relay.rewrite_error then error("claude-code: " .. relay.rewrite_error, 0) end
  if relay.used then
    local cap = relay.capture
    if relay.status ~= 200 or not cap.complete then
      local detail = "status " .. tostring(relay.status or "unknown") .. ", capture "
        .. (cap.complete and "complete" or "incomplete")
      if relay.failure then detail = detail .. ", relay failure " .. relay.failure end
      if relay.denied > 0 then detail = detail .. ", native retries denied " .. relay.denied end
      local said = relay:error_text()
      if said ~= "" then
        said = said:sub(1, 500)
        local billed = billing.rejection(said)
        if billed then error(billed, 0) end
        detail = detail .. ", upstream said: " .. said
      end
      if relay.status == 200 and not cap.complete and said == "" then
        error("claude-code: upstream stream ended before message_stop (" .. detail .. ")", 0)
      elseif relay.status == nil and relay.upstream_failed then
        error("claude-code: upstream connection lost before a response (" .. detail .. ")", 0)
      elseif relay.status ~= nil and relay.status >= 500 then
        error("claude-code: upstream server error (" .. detail .. ")", 0)
      end
      error("claude-code: incomplete upstream response (" .. detail .. ")", 0)
    end
    -- The final message must hold what was streamed (stream.ts finish).
    local content = cap.content()
    local final_text, final_thinking = "", ""
    for _, block in ipairs(content) do
      if block.type == "text" then final_text = final_text .. block.text end
      if block.type == "thinking" then final_thinking = final_thinking .. block.thinking end
    end
    if final_text ~= reply_text or final_thinking ~= streamed_thinking then
      error("claude-code: Claude Code final response differs from its incremental stream", 0)
    end
    for _, block in ipairs(content) do
      if block.type == "tool_use" then
        tool_calls = tool_calls + 1
        local name = block.name:sub(1, #prefix) == prefix and block.name:sub(#prefix + 1) or block.name
        out({ type = "tool_call", id = block.id, name = name, input = block.input })
      end
    end
    stop = cap.stop_reason
    relay_usage = cap.usage
    native = session.keep(request.model, content)
  end

  usage_view.update(rate_limit)
  billing.after_reply(rate_limit)

  -- error_max_turns after a tool call is the normal stop: dontAsk refused the call.
  if result.is_error and relay.denied == 0 and not (result.subtype == "error_max_turns" and tool_calls > 0) then
    error("claude-code: " .. tostring(result.result or result.subtype), 0)
  end
  local usage = claude.usage_event(relay_usage or result.usage or {})
  -- modelUsage is keyed by model id; the model that wrote the most is the one that answered.
  local window, answered, most = nil, nil, -1
  for id, model_usage in pairs(result.modelUsage or {}) do
    local out = type(model_usage) == "table" and tonumber(model_usage.outputTokens) or 0
    if type(model_usage) == "table" and out > most then
      answered, most, window = id, out, model_usage.contextWindow or window
    end
  end
  usage.context_window, usage.model = window, answered
  emit(usage)
  if not request.model and answered then session.set_default_model(answered) end
  if native then session.record(request.purpose, request.model, native) end
  stop = stop or (tool_calls > 0 and "tool_use" or "end_turn")
  emit({ type = "stop", reason = stop })
  return { tool_calls = tool_calls, stop = stop, text = reply_text, native = native }
end

local function stream_turn(request, emit)
  request.model = session.model_to_ask(request.model)
  billing.check()
  local upstream = upstream_url()
  local prepared, native_tools = tools.prepare(request.tools)
  local lines, natives = session.lines(request.messages, request.model)
  local assistants = 0
  for _, line in ipairs(lines) do
    if line.type == "assistant" then assistants = assistants + 1 end
  end
  -- With a plan the launch holds only the first prompt and tools, so the
  -- fingerprint (and the worker) survive later changes.
  local plan = session.plan(request, prepared, native_tools, assistants)
  if plan then
    request.system, request.tools = plan.system, plan.tools
    request.extra_body = tools.extra_body(request.model, plan.native_tools, request.level)
  else
    request.tools = prepared
    request.extra_body = tools.extra_body(request.model, native_tools, request.level)
  end
  local last_user = 0
  for i, line in ipairs(lines) do
    if line.type == "user" then last_user = i end
  end
  if last_user == 0 then error("claude-code: the history has no user message", 0) end
  local hashes = history_hashes(lines)
  local fingerprint = launch_fingerprint(request, upstream)

  for attempt = 1, 2 do
    local w, continuation, retained = acquire(session.id(), request, upstream, fingerprint, hashes, last_user)
    local ok, result = pcall(run_turn, w, request, lines, natives, last_user, continuation, emit, plan)
    w.pulse.over = true
    if not ok and w.pulse.hung then
      result = "claude-code: claude gave no output for " .. idle_timeout_ms() // 1000
        .. " s, so den stopped it. Send the prompt again."
    end
    if ok then
      -- A reply with a tool_use is never a stable tip: Claude Code holds its
      -- inert result, den will append the real one.
      if retained and result.tool_calls == 0 and result.stop ~= "tool_use" and workers[session.id()] == w then
        local count, h = last_user, hashes[last_user]
        -- The next request replays the carrier's native content, so hash that.
        local content = result.native
        if not content and result.text ~= "" then content = { { type = "text", text = result.text } } end
        if content and #content > 0 then
          h = digest(h, canonical_json({ type = "assistant", message = { role = "assistant", content = content } }))
          count = count + 1
        end
        w.seen_count, w.seen_hash, w.last_used, w.busy = count, h, den.now(), false
        return
      end
      close_worker(w, true)
      return
    end
    close_worker(w)
    -- A warm process can hold stale hidden state. A failure before any output
    -- or upstream request showed and charged nothing: replay once on a fresh one.
    if not (continuation and not w.output and not w.relay.used and not w.cancelled and attempt == 1) then
      error(result, 0)
    end
  end
end

den.command("claude-code-status", cli.status, { description = "Show if Claude Code is installed and logged in" })
den.on("session_start", usage_view.start)
den.on("session_start", session.restore)
den.on("branch", session.restore)
den.on("compact", session.drop_track)

den.provider({
  name = "claude-code",
  context_window = 200000,
  models = cli.models,
  stream = function(request, emit)
    stream_turn(request, emit)
  end,
})
