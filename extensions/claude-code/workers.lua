-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- workers: the `claude` processes, each with its relay (ADR 0003, ported from src/claude-cli.ts). It owns the pool, what
-- each worker has seen, and the talk over stdin and stdout.
-- A request that exactly continues the history a worker has seen sends only its last user line; any other request
-- replays on a fresh worker.
local cli = require("cli")
local relays = require("relay")
local wire = require("wire")
local json = den.json
local canonical_json, clone = wire.canonical_json, wire.clone
local workers = {}

local pool = {} -- session id -> idle or busy worker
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

-- Closes a worker. A graceful close ends stdin and waits for the exit, as claude does at the end of its input;
-- one that hangs is killed after 10 s.
local function close_worker(w, graceful)
  for id, other in pairs(pool) do
    if other == w then pool[id] = nil end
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
  for _, w in pairs(pool) do
    if not w.busy and now - w.started >= max_age_ms() then close_worker(w, true) end
  end
end

local function spawn_worker(launch, fingerprint)
  local env = cli.environment()
  local path = cli.path()
  if not path then error("claude-code: " .. cli.install_hint, 0) end
  cli.check_login(path, env)
  -- The prompt holds AGENTS.md and private memories. `claude` may read both files late, so they stay until
  -- den closes; the next launch replaces them.
  local prompt_file = den.fs.temp("claude-system.txt", launch.system or "")
  local settings_file = den.fs.temp("claude-settings.json",
    json.encode({ env = { CLAUDE_CODE_EXTRA_BODY = json.encode(launch.extra_body) } }))
  local relay = relays.start(launch.upstream)
  local args = { "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
    "--include-partial-messages", "--tools", "", "--system-prompt-file", prompt_file,
    "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands", "--max-turns", "1",
    "--permission-mode", "dontAsk", "--no-session-persistence",
    "--settings", settings_file,
    "--mcp-config", '{"mcpServers":{"den":{"type":"sdk","name":"den"}}}' }
  if launch.model then
    table.insert(args, 2, "--model")
    table.insert(args, 3, launch.model)
  end
  env.ANTHROPIC_BASE_URL = relay.url
  local cmd, argv = cli.launch(path, args)
  local ok, proc = pcall(den.proc.spawn, { cmd = cmd, args = argv, env = env, lines = true })
  if not ok then
    relay:close()
    error(proc, 0)
  end
  return { proc = proc, relay = relay, fingerprint = fingerprint, started = den.now(), last_used = den.now(),
    busy = false, initialized = false, tools = launch.tools }
end

-- Hash of everything that must match for a launch to be reusable.
local function launch_fingerprint(launch)
  local bin = den.env("DEN_CLAUDE_BIN") or "claude"
  local env = cli.environment()
  return digest(digest_seed, canonical_json({ bin = bin, cwd = den.cwd(), env = env, model = launch.model or json.null,
    system = launch.system or "", tools = launch.tools or {}, extra_body = den.env("CLAUDE_CODE_EXTRA_BODY") or "",
    -- The thinking settings live in the launch's --settings file, so a level change needs a new process.
    thinking = launch.extra_body.thinking, output_config = launch.extra_body.output_config or json.null,
    upstream = launch.upstream }))
end

-- A worker is reusable when its seen history is exactly the request's history
-- minus the last user line.
local function can_continue(w, hashes, last_user)
  return w.seen_count == last_user - 1 and w.seen_hash == hashes[last_user - 1]
end

-- Returns a worker for the request, whether it continues its history, and whether the pool keeps it.
local function acquire(session, launch, fingerprint, hashes, last_user)
  expire_workers()
  local cached = pool[session]
  if cached and not cached.busy then
    if cached.fingerprint == fingerprint and can_continue(cached, hashes, last_user) then
      cached.busy = true
      return cached, true, true
    end
    close_worker(cached, true)
  end
  local retain = session ~= "" and pool[session] == nil
  if retain then
    local count = 0
    for _ in pairs(pool) do count = count + 1 end
    while count >= max_workers do
      local victim
      for _, w in pairs(pool) do
        if not w.busy and (not victim or w.last_used < victim.last_used) then victim = w end
      end
      if not victim then break end
      close_worker(victim, true)
      count = count - 1
    end
    retain = count < max_workers
  end
  local w = spawn_worker(launch, fingerprint)
  w.busy = true
  if retain then pool[session] = w end
  return w, false, retain
end

-- Sends what the process has not seen of `lines` and reads its answer. Returns the `result` line of the reply, then
-- what relay:finish returns.
local function talk(w, request, last_user, continuation, on_event, on_line)
  local relay, proc, pulse, stderr = w.relay, w.proc, w.pulse, {}
  local lines = request.lines
  local function on_output() pulse.count = pulse.count + 1 end
  local function send(value) proc:write(json.encode(value) .. "\n") end
  relay:begin_turn({ rewrite = request.rewrite, beta = request.beta, on_event = on_event, on_output = on_output })

  -- Reads stdout to the result of the line with this uuid; answers control
  -- requests and passes the other lines to on_line. A result that names other
  -- messages is late output of an earlier turn and is skipped.
  local function pump(uuid, on_line)
    while true do
      local event = proc:read()
      on_output()
      if event.exit ~= nil then
        if event.killed and not pulse.hung then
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
  local result = pump(last.uuid, function(line) on_line(line, relay.used) end)
  return result, relay:finish()
end

--- Runs one request and returns nothing; `play` gives its events to `emit`. The request has
---   session: the id of the den session, "" for none;
---   launch: {model, system, tools, extra_body, upstream}, for a new process;
---   lines: the history as stdin lines; rewrite, beta: see relay:begin_turn.
--- `play(ask, emit)` handles the reply. `ask(on_event, on_line)` sends the request: on_event takes the events that the
--- relay reads, on_line(line, relayed) the lines of stdout, where `relayed` says that the relay has the reply. It
--- returns the `result` line, and the captured reply and the number of denied requests if the relay was used.
--- `play` returns {tool_calls, stop, text, native}: with them the worker knows the history for the next request.
--- It runs again on a fresh process when a warm one fails before it showed or charged anything.
function workers.run(request, emit, play)
  local lines, last_user = request.lines, 0
  for i, line in ipairs(lines) do
    if line.type == "user" then last_user = i end
  end
  if last_user == 0 then error("claude-code: the history has no user message", 0) end
  local hashes = history_hashes(lines)
  local fingerprint = launch_fingerprint(request.launch)

  for attempt = 1, 2 do
    local w, continuation, retained = acquire(request.session, request.launch, fingerprint, hashes, last_user)
    local shown = false
    local ok, result = pcall(function()
      w.pulse = watch_turn(w.proc)
      return play(function(on_event, on_line) return talk(w, request, last_user, continuation, on_event, on_line) end,
        function(event)
          shown = true
          emit(event)
        end)
    end)
    w.pulse.over = true
    if not ok and w.pulse.hung then
      result = "claude-code: claude gave no output for " .. idle_timeout_ms() // 1000
        .. " s, so den stopped it. Send the prompt again."
    end
    if ok then
      -- A reply with a tool_use is never a stable tip: Claude Code holds its
      -- inert result, den will append the real one.
      if retained and result.tool_calls == 0 and result.stop ~= "tool_use" and pool[request.session] == w then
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
    if not (continuation and not shown and not w.relay.used and not w.cancelled and attempt == 1) then
      error(result, 0)
    end
  end
end

return workers
