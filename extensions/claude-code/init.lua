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
local usage_view = require("usage")
local wire = require("wire")
local prefix, strip_prefix, clone, canonical_json = wire.prefix, wire.strip_prefix, wire.clone, wire.canonical_json
local breakpoint, text_block = wire.breakpoint, wire.text_block

-- Tool schemas (transcript.ts withoutNullVariant, normalizeInputSchema, prepareTools).

local function without_null_variant(schema)
  if type(schema) ~= "table" or schema == json.null then return schema end
  local out = {}
  for k, v in pairs(schema) do out[k] = without_null_variant(v) end
  setmetatable(out, getmetatable(schema))
  if #schema > 0 then return out end
  if type(out.type) == "table" and #out.type > 0 then
    local remaining = {}
    for _, t in ipairs(out.type) do
      if t ~= "null" then remaining[#remaining + 1] = t end
    end
    if #remaining ~= #out.type then out.type = #remaining == 1 and remaining[1] or remaining end
  end
  if type(out.anyOf) == "table" and #out.anyOf > 0 then
    local non_null = {}
    for _, branch in ipairs(out.anyOf) do
      if not (type(branch) == "table" and branch.type == "null") then non_null[#non_null + 1] = branch end
    end
    if #non_null == 1 and #non_null ~= #out.anyOf then
      local replacement = non_null[1]
      out.anyOf = nil
      if type(replacement) == "table" then
        for k, v in pairs(replacement) do out[k] = v end
      end
    end
  end
  return out
end

local function normalize_schema(schema)
  local out = without_null_variant(type(schema) == "table" and schema or {})
  for _, key in ipairs({ "oneOf", "allOf", "anyOf" }) do out[key] = nil end
  if not out.type then out.type = "object" end
  if out.type == "object" and type(out.properties) ~= "table" then out.properties = {} end
  return out
end

-- Normalised copies of den's tools, and the same as native tools for the extra
-- body. Refuses names that are not unique ASCII identifiers.
local function prepare_tools(tools)
  -- Decoded lists stay lists when empty: a summary call has no tools, and Claude Code rejects `{}`.
  local seen, prepared, native = {}, json.decode("[]"), json.decode("[]")
  for _, tool in ipairs(tools or {}) do
    if type(tool.name) ~= "string" or not tool.name:match("^[A-Za-z0-9_%-]+$") or #tool.name > 50 or seen[tool.name] then
      error("claude-code: Claude Code tool names must be unique ASCII identifiers of at most 50 characters"
        .. " (" .. tostring(tool.name):sub(1, 60) .. ")", 0)
    end
    seen[tool.name] = true
    local schema = normalize_schema(tool.parameters)
    prepared[#prepared + 1] = { name = tool.name, description = tool.description, parameters = schema }
    native[#native + 1] = { name = prefix .. tool.name, description = tool.description, input_schema = schema }
  end
  return prepared, native
end

-- Thinking support by model (model-catalog.ts supportsAdaptiveThinking,
-- supportsDisabledThinking): Haiku has no adaptive thinking and accepts
-- `disabled`; any other model is assumed adaptive and rejects `disabled`.
local function supports_adaptive(model)
  return not (model or ""):lower():find("haiku", 1, true)
end

-- Thinking level to effort (transcript.ts buildExtraBody). `off` takes pi's no-reasoning
-- branch, which hides the thinking. `medium` (the default) has the effort of that branch,
-- but shows the thinking.
local efforts = { minimal = "low", low = "low", medium = "low", high = "high", xhigh = "xhigh" }

-- transcript.ts buildExtraBody. A model without adaptive thinking (Haiku) keeps
-- thinking disabled at every level: it accepts no effort.
local function extra_body(model, native_tools, level)
  local body = { tools = native_tools }
  local effort = efforts[level]
  if effort and supports_adaptive(model) then
    body.thinking = { type = "adaptive", display = "summarized" }
    body.output_config = { effort = effort }
  elseif supports_adaptive(model) then
    body.thinking = { type = "adaptive" }
    body.output_config = { effort = "low" }
  else
    body.thinking = { type = "disabled" }
    body.context_management = json.decode('{"edits":[]}')
  end
  return body
end

-- Native tool changes (transcript.ts NATIVE_TOOL_CHANGES_BETA, model-catalog.ts
-- supportsNativeToolChanges). pi reads the support from pi-ai's model data; den keeps
-- a table of the models that accept the beta (those with supportsMidConvoToolChanges).
local native_beta = "mid-conversation-tool-changes-2026-07-01"
-- Aliases as the installed Claude Code resolves them (checked with `claude -p --model <alias>`, 2026-12-28).
local model_aliases = { sonnet = "claude-sonnet-5-6", haiku = "claude-haiku-5-5",
  ["claude-haiku-4-5"] = "claude-haiku-4-5-20251001", opus = "claude-opus-5-6", fable = "claude-fable-5-2" }
local native_tool_change_models = { ["claude-fable-5"] = true, ["claude-fable-5-1"] = true, ["claude-fable-5-2"] = true,
  ["claude-haiku-5-5"] = true, ["claude-opus-4-8"] = true, ["claude-opus-5"] = true, ["claude-opus-5-5"] = true,
  ["claude-opus-5-6"] = true, ["claude-sonnet-5-5"] = true, ["claude-sonnet-5-6"] = true }

local function supports_native_tool_changes(model)
  -- Without --model the model is unknown: stay on today's behaviour.
  if not model then return false end
  local id = model:gsub("%[1m%]$", "")
  if id == "default" then id = model_aliases.opus end
  return native_tool_change_models[model_aliases[id] or id] == true
end

-- transcript.ts DEFERRED_TOOL_PLACEHOLDER. Decoded, so the keys keep their order.
local function deferred_placeholder()
  return json.decode('{"name":"__den_deferred_placeholder__","description":"Reserved placeholder. Never available. '
    .. 'Never call this.","input_schema":{"type":"object","properties":{},"required":[]},"defer_loading":true}')
end

local function native_tool_id(id)
  return (tostring(id):gsub("[^%w_%-]", "_"):sub(1, 64))
end

-- Signed thinking (transcript.ts assistantProjection, replayCarrier, assistantContent).
-- The relay's captured message is the native assistant content. It is kept as a
-- carrier with a projection: the joined text and the tool calls, as den sees
-- them. den's own message replays the native content only while its
-- projection is the same; otherwise it replays den's content, without thinking.
-- Carriers are in a list for each projection. The session file has them too (record_call), so a
-- resumed session replays its thinking.
-- A switch to another provider drops them (ADR 0005).
local carriers = {}

local function projection_key(blocks, tool_name)
  local text, calls = {}, {}
  for _, b in ipairs(blocks) do
    if b.type == "text" then
      text[#text + 1] = b.text or ""
    elseif b.type == "tool_call" or b.type == "tool_use" then
      calls[#calls + 1] = { id = b.id, name = tool_name(b.name), input = b.input or {} }
    end
  end
  return canonical_json({ text = (table.concat(text):gsub("^%s+", ""):gsub("%s+$", "")), tool_calls = calls })
end

local function den_projection(content) return projection_key(content, function(n) return n end) end
local function native_projection(content) return projection_key(content, strip_prefix) end

-- The captured blocks as the wire carries them (transcript.ts nativeContent shapes).
-- Blocks come from decoded templates, so their keys keep the order of the API.
local function native_content(blocks)
  local out = {}
  for _, b in ipairs(blocks) do
    local block
    if b.type == "text" then
      block = json.decode('{"type":"text","text":""}')
      block.text = b.text or ""
    elseif b.type == "thinking" then
      block = json.decode('{"type":"thinking","thinking":"","signature":""}')
      block.thinking, block.signature = b.thinking or "", b.signature or ""
    elseif b.type == "redacted_thinking" then
      block = json.decode('{"type":"redacted_thinking","data":""}')
      block.data = b.data or ""
    elseif b.type == "tool_use" then
      block = json.decode('{"type":"tool_use","id":"","name":"","input":{}}')
      block.id, block.name, block.input = b.id, b.name, b.input or {}
    end
    if block then out[#out + 1] = block end
  end
  return out
end

local function record_carrier(session, model, content)
  local list = carriers[session]
  if not list then
    list = {}
    carriers[session] = list
  end
  local key = native_projection(content)
  list[key] = list[key] or {}
  table.insert(list[key], { model = model or json.null, content = content })
end

-- The content of a tool result: its text, or its text and image blocks. The data of an image is a
-- marker that den.http.open replaces with the bytes, so they never pass through Lua.
local function tool_result_content(block)
  if not block.images then return block.content end
  local content = { { type = "text", text = block.content } }
  for _, image in ipairs(block.images) do
    content[#content + 1] = { type = "image",
      source = { type = "base64", media_type = image.media_type, data = "den-image:" .. image.id } }
  end
  return content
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

-- den messages to stdin lines: adjacent user and tool messages merge into one
-- user line; tool names get the MCP prefix. The second result maps an assistant
-- line to the native content of its carrier, where one matches.
local function history_lines(messages, session, model)
  local lines, natives = {}, {}
  local pools, taken = carriers[session] or {}, {}
  for _, message in ipairs(messages) do
    local content = {}
    local native
    if message.role == "assistant" and #message.content > 0 then
      local key = den_projection(message.content)
      local pool = pools[key]
      local at = (taken[key] or 0) + 1
      if pool and pool[at] and pool[at].model == (model or json.null) then
        taken[key] = at
        native = pool[at].content
      end
    end
    for _, block in ipairs(message.content) do
      if block.type == "text" then
        content[#content + 1] = { type = "text", text = block.text }
      elseif block.type == "tool_call" then
        content[#content + 1] = { type = "tool_use", id = native_tool_id(block.id), name = prefix .. block.name, input = block.input or {} }
      elseif block.type == "tool_result" then
        content[#content + 1] = { type = "tool_result", tool_use_id = native_tool_id(block.id), content = tool_result_content(block),
          is_error = block.is_error or nil }
      end
    end
    local role = message.role == "assistant" and "assistant" or "user"
    local last = lines[#lines]
    if native then
      local line = { type = role, message = { role = role, content = clone(native) } }
      natives[line] = native
      lines[#lines + 1] = line
    elseif #content == 0 then
      -- An empty reply has nothing to replay.
    elseif last and role == "user" and last.type == "user" then
      for _, block in ipairs(content) do table.insert(last.message.content, block) end
    else
      lines[#lines + 1] = { type = role, message = { role = role, content = content } }
    end
  end
  return lines, natives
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

-- The recorded system messages for each den session.
local session_id = ""
local snapshots = {}

-- Tool and system prompt changes (transcript.ts prepareNativeTranscript). den has
-- no system messages in its history, so the extension tracks the prompt and the
-- tool list of each call for each session. A change first seen in a call that
-- holds N assistant messages sits before assistant N: it is the system message
-- that comes after assistant N-1. The result is a plan, or nil when this call
-- falls back to the current prompt and tools (no support for the beta, no tools
-- in the first call, a redefined tool). A fallback stays for the session.
local tracks = {}

-- What the session file has already, and the function that adds the rest (at the end of this file).
local recorded_track, recorded_snapshot, recorded_default
local record_call

local function reference_block(kind, name)
  local block = json.decode('{"type":"tool_addition","tool":{"type":"tool_reference","name":""}}')
  block.type, block.tool.name = kind, prefix .. name
  return block
end

local function native_plan(session, request, prepared, native_tools, assistants)
  if request.purpose == "compact" then return nil end
  if not supports_native_tool_changes(request.model) then
    tracks[session] = nil
    return nil
  end
  local t = tracks[session]
  if t and assistants < t.assistants then t = nil end -- the history shrank: a branch or a compaction
  local system = request.system or ""
  if not t then
    t = { fallback = #prepared == 0, initial_system = system, system = system, initial = prepared, initial_set = {},
      declared = {}, defs = {}, native = {}, current = {}, deltas = {} }
    for i, tool in ipairs(prepared) do
      t.initial_set[tool.name], t.current[tool.name] = true, true
      t.declared[i], t.defs[tool.name], t.native[tool.name] = tool.name, canonical_json(tool), native_tools[i]
    end
    t.names = {}
    for i, tool in ipairs(prepared) do t.names[i] = tool.name end
    tracks[session] = t
  elseif not t.fallback then
    local blocks, now, names = {}, {}, {}
    if system ~= t.system then
      blocks[1] = text_block("The system prompt changed. The new system prompt:\n\n" .. system)
    end
    for i, tool in ipairs(prepared) do
      now[tool.name], names[i] = true, tool.name
      local def = canonical_json(tool)
      if t.defs[tool.name] == nil then
        t.declared[#t.declared + 1], t.defs[tool.name], t.native[tool.name] = tool.name, def, native_tools[i]
      elseif t.defs[tool.name] ~= def then
        t.fallback = true
      end
    end
    if not t.fallback then
      for _, name in ipairs(t.names) do
        if not now[name] then blocks[#blocks + 1] = reference_block("tool_removal", name) end
      end
      for _, name in ipairs(names) do
        if not t.current[name] then blocks[#blocks + 1] = reference_block("tool_addition", name) end
      end
      if #blocks > 0 then t.deltas[#t.deltas + 1] = { before = assistants, blocks = blocks } end
      t.system, t.current, t.names = system, now, names
    end
  end
  t.assistants = assistants
  if t.fallback then return nil end

  local tools = {}
  for _, tool in ipairs(t.initial) do tools[#tools + 1] = clone(t.native[tool.name]) end
  tools[#tools].cache_control = breakpoint()
  tools[#tools + 1] = deferred_placeholder()
  for _, name in ipairs(t.declared) do
    if not t.initial_set[name] then
      local tool = clone(t.native[name])
      tool.defer_loading = true
      tools[#tools + 1] = tool
    end
  end
  local injections = {}
  for i, delta in ipairs(t.deltas) do
    injections[i] = { before = delta.before < assistants and delta.before or nil, blocks = delta.blocks }
  end
  return { system = t.initial_system, tools = t.initial, native_tools = tools, injections = injections }
end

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
        if not seen[native_beta] then merged[#merged + 1] = native_beta end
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

-- Another provider hides the item; a switch back shows the last usage again.
den.on("model", function(e)
  if e.provider ~= "claude-code" then
    -- ADR 0005: signed thinking from before a switch is not replayed; the
    -- tool and prompt tracking starts again too.
    if carriers[session_id] or tracks[session_id] then den.record({ dropped = true }) end
    carriers[session_id], tracks[session_id] = nil, nil
    recorded_track = nil
    usage_view.hide()
  else
    usage_view.show_last()
  end
end)

-- The model that answers with no --model. The core pins it as the session
-- model after the first reply; a request for it then counts as no model, so
-- the warm process and the tool handling stay as they were.
local default_model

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
      { lines = lines, natives = natives, plan = plan, system_messages = snapshots[session_id] })
    snapshots[session_id] = system_messages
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
    native = native_content(content)
    record_carrier(session_id, request.model, native)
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
  if not request.model and answered then default_model = answered end
  if native then record_call(request.purpose, request.model, native) end
  stop = stop or (tool_calls > 0 and "tool_use" or "end_turn")
  emit({ type = "stop", reason = stop })
  return { tool_calls = tool_calls, stop = stop, text = reply_text, native = native }
end

local function stream_turn(request, emit)
  if request.model and request.model == default_model then request.model = nil end
  billing.check()
  local upstream = upstream_url()
  local prepared, native_tools = prepare_tools(request.tools)
  local lines, natives = history_lines(request.messages, session_id, request.model)
  local assistants = 0
  for _, line in ipairs(lines) do
    if line.type == "assistant" then assistants = assistants + 1 end
  end
  -- With a plan the launch holds only the first prompt and tools, so the
  -- fingerprint (and the worker) survive later changes.
  local plan = native_plan(session_id, request, prepared, native_tools, assistants)
  if plan then
    request.system, request.tools = plan.system, plan.tools
    request.extra_body = extra_body(request.model, plan.native_tools, request.level)
  else
    request.tools = prepared
    request.extra_body = extra_body(request.model, native_tools, request.level)
  end
  local last_user = 0
  for i, line in ipairs(lines) do
    if line.type == "user" then last_user = i end
  end
  if last_user == 0 then error("claude-code: the history has no user message", 0) end
  local hashes = history_hashes(lines)
  local fingerprint = launch_fingerprint(request, upstream)
  local session = session_id

  for attempt = 1, 2 do
    local w, continuation, retained = acquire(session, request, upstream, fingerprint, hashes, last_user)
    local ok, result = pcall(run_turn, w, request, lines, natives, last_user, continuation, emit, plan)
    w.pulse.over = true
    if not ok and w.pulse.hung then
      result = "claude-code: claude gave no output for " .. idle_timeout_ms() // 1000
        .. " s, so den stopped it. Send the prompt again."
    end
    if ok then
      -- A reply with a tool_use is never a stable tip: Claude Code holds its
      -- inert result, den will append the real one.
      if retained and result.tool_calls == 0 and result.stop ~= "tool_use" and workers[session] == w then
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

-- What the prompt cache depends on: the signed thinking, the tool and prompt changes, the system messages of
-- Claude Code and whether the model is its default. Without them the next request has other bytes, and the
-- whole context is written to the cache again. So each call records what is new, as pi does (ADR 0014).
function record_call(purpose, model, content)
  if purpose == "compact" then return end
  local t = tracks[session_id]
  local state = t and #t.deltas .. tostring(t.fallback)
  local data = { model = model, content = content }
  if state ~= recorded_track then data.track, data.no_track = t, t == nil or nil end
  if snapshots[session_id] ~= recorded_snapshot then data.snapshot = snapshots[session_id] end
  if default_model ~= recorded_default then data.default_model = default_model end
  recorded_track, recorded_snapshot, recorded_default = state, snapshots[session_id], default_model
  den.record(data)
end

-- Forgets the tools and prompts so far; the next call starts from those it has.
local function drop_track()
  if not tracks[session_id] then return end
  tracks[session_id] = nil
  if recorded_track then den.record({ no_track = true }) end
  recorded_track = nil
end

local function restore(event)
  session_id = event.session_id or ""
  carriers[session_id], tracks[session_id], snapshots[session_id] = nil, nil, nil
  local track
  for _, r in ipairs(event.records or {}) do
    if r.dropped then carriers[session_id] = nil end
    if r.dropped or r.no_track then track = nil end
    if r.content then record_carrier(session_id, r.model, r.content) end
    track = r.track or track
    snapshots[session_id] = r.snapshot or snapshots[session_id]
    default_model = r.default_model or default_model
  end
  -- An empty list decodes as an empty object, which cannot grow as a list.
  if track and #track.deltas == 0 then track.deltas = {} end
  if track and #track.initial == 0 then track = nil end
  tracks[session_id] = track
  recorded_track = track and #track.deltas .. tostring(track.fallback)
  recorded_snapshot, recorded_default = snapshots[session_id], default_model
end
den.command("claude-code-status", cli.status, { description = "Show if Claude Code is installed and logged in" })
den.on("session_start", usage_view.start)
den.on("session_start", restore)
den.on("branch", restore)
-- The places of the changes count the replies, and a compaction takes replies away.
den.on("compact", function() drop_track() end)

den.provider({
  name = "claude-code",
  context_window = 200000,
  models = cli.models,
  stream = function(request, emit)
    stream_turn(request, emit)
  end,
})
