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
-- Settings: `den --model <name>` picks the model; DEN_CLAUDE_BIN names the
-- `claude` executable (default: `claude` on PATH); DEN_CLAUDE_UPSTREAM the
-- upstream (https, or http on loopback; default https://api.anthropic.com);
-- DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 allows overage billing.

local json = den.json
local prefix = "mcp__den__"

-- Variables that switch Claude Code away from the subscription billing.
-- The first group refuses any value; the second are flags ("0/false/no/off" = off).
local billing_values = { "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_FOUNDRY_API_KEY" }
local billing_flags = { "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY" }

local function flag_on(value)
  local v = value and value:gsub("^%s+", ""):gsub("%s+$", ""):lower()
  return v ~= nil and v ~= "" and v ~= "0" and v ~= "false" and v ~= "no" and v ~= "off"
end

local child_env = {
  ANTHROPIC_API_KEY = json.null,
  CLAUDE_CODE_EXTRA_BODY = json.null,
  CLAUDE_CODE_ENTRYPOINT = "den",
  CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1",
  CLAUDE_CODE_DISABLE_CLAUDE_MDS = "1",
  DISABLE_AUTO_COMPACT = "1",
  DISABLE_COMPACT = "1",
  CLAUDE_CODE_MAX_RETRIES = "0",
  DISABLE_TELEMETRY = "1",
  DISABLE_ERROR_REPORTING = "1",
  DISABLE_AUTOUPDATER = "1",
  DISABLE_FEEDBACK_COMMAND = "1",
  CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL = "1",
  CLAUDE_CODE_DISABLE_FILE_MENTIONS = "1",
  CLAUDE_CODE_TOTAL_TOKENS_REMINDER = "off",
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1",
  ENABLE_TOOL_SEARCH = "false",
}

-- One system prompt file for each den process, rewritten for each request.
-- den.env serves only after loading, so the path is set on first use.
local prompt_file
local function system_prompt_file(text)
  prompt_file = prompt_file or (den.env("TMPDIR") or den.env("TEMP") or den.env("TMP") or "/tmp")
    .. (den.platform() == "windows" and "\\" or "/")
    .. string.format("den-claude-%08x.txt", math.random(0, 0x7fffffff))
  den.fs.write(prompt_file, text)
  return prompt_file
end

-- den messages to stdin lines: adjacent user and tool messages merge into one
-- user line; tool names get the MCP prefix.
local function history_lines(messages)
  local lines = {}
  for _, message in ipairs(messages) do
    local content = {}
    for _, block in ipairs(message.content) do
      if block.type == "text" then
        content[#content + 1] = { type = "text", text = block.text }
      elseif block.type == "tool_call" then
        content[#content + 1] = { type = "tool_use", id = block.id, name = prefix .. block.name, input = block.input or {} }
      elseif block.type == "tool_result" then
        content[#content + 1] = { type = "tool_result", tool_use_id = block.id, content = block.content,
          is_error = block.is_error or nil }
      end
    end
    local role = message.role == "assistant" and "assistant" or "user"
    local last = lines[#lines]
    if #content == 0 then
      -- An empty reply has nothing to replay.
    elseif last and role == "user" and last.type == "user" then
      for _, block in ipairs(content) do table.insert(last.message.content, block) end
    else
      lines[#lines + 1] = { type = role, message = { role = role, content = content } }
    end
  end
  return lines
end

-- The JSON-RPC reply of the inert MCP server to one message from Claude Code.
local function mcp_reply(message, tools)
  local result
  if message.method == "initialize" then
    result = { protocolVersion = message.params and message.params.protocolVersion or "2025-06-18",
      capabilities = { tools = {} }, serverInfo = { name = "den", version = "1" } }
  elseif message.method == "tools/list" then
    local list = {}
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

local function check_billing()
  for _, name in ipairs(billing_values) do
    local value = den.env(name)
    if value and value ~= "" then
      error("claude-code: " .. name .. " is set; it changes the billing away from the Claude subscription. Unset it.", 0)
    end
  end
  for _, name in ipairs(billing_flags) do
    if flag_on(den.env(name)) then
      error("claude-code: " .. name .. " is set; it changes the billing away from the Claude subscription. Unset it.", 0)
    end
  end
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

-- Anthropic reroutes some requests to usage credits with these messages.
local function usage_credits_rejection(message)
  local m = message:lower()
  return m:find("third-party apps now draw from your extra usage", 1, true) or m:find("out of extra usage", 1, true)
    or m:find("draw from your usage credits", 1, true) or m:find("draws from your usage credits", 1, true)
end

local function billing_rejection(message)
  return "Claude Code billing: Anthropic did not accept this request on your Claude plan limits and wants to charge "
    .. "it to usage credits. Den will not retry it. To allow usage credits, set DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1. "
    .. "Original error: " .. message
end

-- Collects the message of an Anthropic SSE stream (turn-relay.ts AnthropicCapture).
local function new_capture(on_event)
  local c = { complete = false, blocks = {}, args = {}, pending = "" }
  local function apply(e)
    if e.type == "message_start" then
      c.message = { usage = e.message and e.message.usage or {}, stop_reason = e.message and e.message.stop_reason }
    elseif e.type == "content_block_start" then
      local b = {}
      for k, v in pairs(e.content_block) do b[k] = v end
      c.blocks[e.index + 1] = b
    elseif e.type == "content_block_delta" then
      local b, d = c.blocks[e.index + 1], e.delta
      if not b then return end
      if d.type == "text_delta" and b.type == "text" then b.text = (b.text or "") .. d.text
      elseif d.type == "thinking_delta" and b.type == "thinking" then b.thinking = (b.thinking or "") .. d.thinking
      elseif d.type == "signature_delta" and b.type == "thinking" then b.signature = (b.signature or "") .. d.signature
      elseif d.type == "input_json_delta" and b.type == "tool_use" then
        c.args[e.index + 1] = (c.args[e.index + 1] or "") .. d.partial_json
      end
    elseif e.type == "content_block_stop" then
      local b, raw = c.blocks[e.index + 1], c.args[e.index + 1]
      if b and b.type == "tool_use" and raw then
        b.input = raw:find("%S") and json.decode(raw) or {}
        c.args[e.index + 1] = nil
      end
    elseif e.type == "message_delta" and c.message then
      if e.delta and e.delta.stop_reason then c.message.stop_reason = e.delta.stop_reason end
      for k, v in pairs(e.usage or {}) do c.message.usage[k] = v end
    elseif e.type == "message_stop" then
      c.complete = c.message ~= nil and c.message.stop_reason ~= nil and next(c.args) == nil
    elseif e.type == "error" then
      local err = e.error or {}
      local parts = {}
      if err.type then parts[#parts + 1] = err.type end
      if err.message then parts[#parts + 1] = err.message end
      c.error = #parts > 0 and table.concat(parts, ": ") or "unknown stream error"
    end
  end
  function c:feed(chunk)
    self.pending = self.pending .. chunk:gsub("\r", "")
    while true do
      local i, j = self.pending:find("\n\n", 1, true)
      if not i then return end
      local frame = self.pending:sub(1, i - 1)
      self.pending = self.pending:sub(j + 1)
      local data = {}
      for line in (frame .. "\n"):gmatch("([^\n]*)\n") do
        if line:sub(1, 5) == "data:" then data[#data + 1] = line:sub(6):gsub("^%s+", "") end
      end
      local text = table.concat(data, "\n")
      if text ~= "" and text ~= "[DONE]" then
        local event = json.decode(text)
        apply(event)
        if on_event then on_event(event) end
      end
    end
  end
  function c:content()
    local list = {}
    for i = 1, #self.blocks do list[#list + 1] = self.blocks[i] end
    return list
  end
  return c
end

local stripped_request = { host = true, connection = true, ["content-length"] = true, ["transfer-encoding"] = true,
  ["proxy-authorization"] = true, ["proxy-connection"] = true, ["accept-encoding"] = true }
local stripped_response = { connection = true, ["transfer-encoding"] = true, server = true, date = true,
  ["content-length"] = true }

-- Decoded, so the keys keep the order Claude Code writes: type, then ttl.
local function breakpoint() return json.decode('{"type":"ephemeral","ttl":"1h"}') end

-- Removes every cache_control below a value (claude-cli.ts withoutCacheControl).
local function without_cache_control(value)
  if type(value) ~= "table" or value == json.null then return end
  value.cache_control = nil
  for _, child in pairs(value) do without_cache_control(child) end
end

-- One 1h breakpoint on the last block of a message; string content becomes one
-- text block (claude-cli.ts setCacheBreakpoint).
local function set_cache_breakpoint(message)
  local content = message.content
  if type(content) == "string" then
    local block = json.decode('{"type":"text","text":""}')
    block.text = content
    block.cache_control = breakpoint()
    message.content = { block }
  elseif type(content) == "table" and #content > 0 then
    for _, block in ipairs(content) do
      if type(block) == "table" then block.cache_control = nil end
    end
    if type(content[#content]) == "table" then content[#content].cache_control = breakpoint() end
  end
end

-- claude-cli.ts setReplayCacheBreakpoints: with 3 or more user messages, the
-- native system messages lose their markers and the previous queried user
-- message gets one; the final message always gets one.
local function set_message_breakpoints(messages)
  local users = {}
  for i, message in ipairs(messages) do
    if message.role == "user" then users[#users + 1] = i end
  end
  if #users >= 3 then
    for _, message in ipairs(messages) do
      if message.role == "system" then without_cache_control(message.content) end
    end
    set_cache_breakpoint(messages[users[#users - 1]])
  end
  if #messages > 0 then set_cache_breakpoint(messages[#messages]) end
end

-- claude-cli.ts normalizeLeadingSystemCache: one breakpoint, on the last system block.
local function normalize_system_cache(system)
  if type(system) ~= "table" or #system == 0 then return end
  for _, block in ipairs(system) do
    if type(block) == "table" then block.cache_control = nil end
  end
  if type(system[#system]) == "table" then system[#system].cache_control = breakpoint() end
end

-- Blocks are built from decoded templates, so their keys keep the order Claude
-- Code writes (type first): the encoder sorts only keys it has not seen.
local function text_block(text)
  local block = json.decode('{"type":"text","text":""}')
  block.text = text
  return block
end

local function is_block(value) return type(value) == "table" and value ~= json.null end

-- Claude Code's note after an image it downscaled (claude-cli.ts isImageScaleNote).
local function is_image_scale_note(block)
  return is_block(block) and block.type == "text" and type(block.text) == "string"
    and block.text:find("^%[Image: original %d+x%d+") ~= nil
end

-- A den block in the shape of the wire (transcript.ts userContent, toolResultContent).
local function canonical_block(block)
  if block.type == "text" then return text_block(block.text) end
  if block.type == "tool_result" then
    local out = json.decode('{"type":"tool_result","tool_use_id":"","content":""}')
    out.tool_use_id, out.content, out.is_error = block.tool_use_id, block.content, block.is_error
    return out
  end
  return json.decode(json.encode(block))
end

-- Rebuilds one native user message from den's blocks (claude-cli.ts
-- alignCanonicalContent): den's blocks are matched in order, by type (and
-- tool_use_id), to Claude Code's, and whatever Claude Code added is dropped.
-- Its copies of images stay, with the scale note after them.
local function align_content(canonical, wire, where)
  local output, cursor = {}, 1
  for _, block in ipairs(canonical) do
    local index
    for i = cursor, #wire do
      local c = wire[i]
      if is_block(c) and c.type == block.type and (block.type ~= "tool_result" or c.tool_use_id == block.tool_use_id) then
        index = i
        break
      end
    end
    if not index then
      error("Claude Code request lost a " .. tostring(block.type) .. " block in " .. where, 0)
    end
    cursor = index + 1
    if block.type == "image" then
      output[#output + 1] = wire[index]
      without_cache_control(wire[index])
      if is_image_scale_note(wire[cursor]) then
        without_cache_control(wire[cursor])
        output[#output + 1] = wire[cursor]
        cursor = cursor + 1
      end
    else
      output[#output + 1] = canonical_block(block)
    end
  end
  return output
end

-- Replaces the content of every native user message with den's (claude-cli.ts
-- restoreCanonicalUserContent). A count mismatch fails the turn.
local function restore_user_content(messages, lines)
  local canonical, native = {}, {}
  for _, line in ipairs(lines) do
    if line.type == "user" then canonical[#canonical + 1] = line end
  end
  for _, message in ipairs(messages) do
    if type(message) == "table" and message.role == "user" then native[#native + 1] = message end
  end
  if #native ~= #canonical then
    error("Claude Code request has " .. #native .. " user messages where den's history has " .. #canonical, 0)
  end
  for i, message in ipairs(native) do
    local wire = message.content
    if type(wire) == "string" then wire = { text_block(wire) } elseif type(wire) ~= "table" then wire = {} end
    -- Keep Claude Code's breakpoint on the message even if it marked a dropped block.
    local marker
    for j = #wire, 1, -1 do
      if is_block(wire[j]) and wire[j].cache_control then
        marker = wire[j].cache_control
        break
      end
    end
    local content = align_content(canonical[i].message.content, wire, "user message " .. (i - 1))
    if marker and #content > 0 then content[#content].cache_control = marker end
    message.content = content
  end
end

local function content_text(content)
  if type(content) == "string" then return content end
  if type(content) ~= "table" then return "" end
  local parts = {}
  for _, block in ipairs(content) do
    parts[#parts + 1] = is_block(block) and type(block.text) == "string" and block.text or ""
  end
  return table.concat(parts)
end

-- The initial native system messages (environment, date) of a request: those
-- after the first user message, and a trailing date reminder (claude-cli.ts
-- deriveInitialSystemMessages). Kept as JSON text; nil when there are none.
local function derive_system_messages(messages)
  if not (messages[1] and messages[1].role == "user") then return nil end
  local stop = 2
  while messages[stop] and messages[stop].role == "system" do stop = stop + 1 end
  local systems = {}
  for i = 2, stop - 1 do systems[#systems + 1] = messages[i] end
  local tail = #messages + 1
  while tail > stop and messages[tail - 1].role == "system" do tail = tail - 1 end
  for i = tail, #messages do systems[#systems + 1] = messages[i] end
  if #systems == 0 then return nil end
  return json.encode(systems)
end

-- Puts the recorded system messages back after the first user message and
-- drops trailing system messages whose text they already hold.
local function restore_system_messages(messages, snapshot)
  local stop = 2
  while messages[stop] and messages[stop].role == "system" do stop = stop + 1 end
  for _ = 2, stop - 1 do table.remove(messages, 2) end
  local initial = json.decode(snapshot)
  local texts = {}
  for i, message in ipairs(initial) do
    table.insert(messages, 1 + i, message)
    texts[i] = content_text(message.content)
  end
  local initial_text = table.concat(texts, "\n")
  while #messages > 0 and messages[#messages].role == "system" do
    local text = content_text(messages[#messages].content)
    if text == "" or not initial_text:find(text, 1, true) then break end
    table.remove(messages)
  end
end

-- The recorded system messages for each den session (the extension's memory;
-- a resumed session records anew).
local session_id = ""
local snapshots = {}
den.on("session_start", function(event) session_id = event.session_id or "" end)

-- Rewrites a request body: den's own user content (claude-cli.ts
-- rewriteInitialRequest), the stable native system messages, and the cache
-- breakpoints. A body that is not a Messages request goes through unchanged;
-- a request that no longer lines up with den's history raises.
local function rewrite_request(body, lines)
  local ok, payload = pcall(json.decode, body)
  if not ok or type(payload) ~= "table" or type(payload.messages) ~= "table" then return body end
  local messages = payload.messages
  local first = messages[1]
  if type(first) ~= "table" or first.role ~= "user" then
    error("Claude Code request is missing its initial user message", 0)
  end
  local recorded = snapshots[session_id]
  if not recorded then snapshots[session_id] = derive_system_messages(messages) end
  restore_user_content(messages, lines)
  if recorded then restore_system_messages(messages, recorded) end
  normalize_system_cache(payload.system)
  set_message_breakpoints(messages)
  return json.encode(payload)
end

-- Starts the loopback relay for one turn (turn-relay.ts TurnRelay). It forwards
-- one POST /v1/messages unchanged and streams the reply back.
local function start_relay(upstream, on_event, lines)
  local relay = { used = false, denied = 0, active = 0, capture = new_capture(on_event), error_body = "" }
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
      local rewrote, rewritten = pcall(rewrite_request, req.body, lines)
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
        if res.status == 200 then
          relay.capture:feed(chunk)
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
  relay.server = den.http.serve({ handler = handle })
  function relay:error_text()
    if self.capture.error then return self.capture.error end
    local ok, payload = pcall(json.decode, self.error_body)
    local message = ok and type(payload) == "table" and type(payload.error) == "table" and payload.error.message
    return type(message) == "string" and message or ""
  end
  function relay:close()
    pcall(self.server.close, self.server)
  end
  return relay
end

local function start(model, system, base_url)
  local bin = den.env("DEN_CLAUDE_BIN") or "claude"
  local path = den.proc.which(bin)
  if not path then
    error("claude-code: `" .. bin .. "` not found. Install Claude Code: https://docs.claude.com/en/docs/claude-code", 0)
  end
  local args = { "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
    "--include-partial-messages", "--tools", "", "--system-prompt-file", system_prompt_file(system), "--setting-sources", "",
    "--strict-mcp-config", "--disable-slash-commands", "--max-turns", "1", "--permission-mode", "dontAsk",
    "--no-session-persistence", "--mcp-config", '{"mcpServers":{"den":{"type":"sdk","name":"den"}}}' }
  if model then
    table.insert(args, 2, "--model")
    table.insert(args, 3, model)
  end
  local env = {}
  for k, v in pairs(child_env) do env[k] = v end
  env.ANTHROPIC_BASE_URL = base_url
  return den.proc.spawn({ cmd = path, args = args, env = env, lines = true })
end

local function stream_turn(request, emit, cleanup)
    check_billing()
    local upstream = upstream_url()
    local stop, tool_calls = nil, 0
    local relay_usage
    local lines = history_lines(request.messages)
    local relay = start_relay(upstream, function(e)
      if e.type == "content_block_delta" and e.delta.type == "text_delta" then
        emit({ type = "text", text = e.delta.text })
      elseif e.type == "content_block_delta" and e.delta.type == "thinking_delta" then
        emit({ type = "thinking", text = e.delta.thinking })
      end
    end, lines)
    cleanup[#cleanup + 1] = function() relay:close() end
    local proc = start(request.model, request.system, relay.server.url)
    cleanup[#cleanup + 1] = function() proc:kill() end
    local stderr = {}
    local function send(value) proc:write(json.encode(value) .. "\n") end
    local function fail(message)
      pcall(proc.kill, proc)
      error("claude-code: " .. message, 0)
    end

    -- Reads stdout to the next `result`; answers control requests and passes
    -- the other lines to on_line. Returns the result.
    local function pump(on_line)
      while true do
        local event = proc:read()
        if event.exit ~= nil then
          if relay.rewrite_error then error("claude-code: " .. relay.rewrite_error, 0) end
          local detail = table.concat(stderr, "\n")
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
            return line
          elseif line.type == "control_request" then
            local response = {}
            if line.request.subtype == "mcp_message" then
              response.mcp_response = mcp_reply(line.request.message, request.tools)
            end
            send({ type = "control_response",
              response = { subtype = "success", request_id = line.request_id, response = response } })
          elseif on_line then
            on_line(line)
          end
        end
      end
    end

    send({ type = "control_request", request_id = "init1",
      request = { subtype = "initialize", sdkMcpServers = { "den" } } })
    local last_user = 0
    for i, line in ipairs(lines) do
      if line.type == "user" then last_user = i end
    end
    if last_user == 0 then fail("the history has no user message") end
    for i = 1, last_user - 1 do
      local line = lines[i]
      if line.type == "user" then line.shouldQuery = false end
      send(line)
      if line.type == "user" then pump() end
    end
    send(lines[last_user])

    local rate_limit
    local result = pump(function(line)
      if relay.used then
        -- The relay reads the reply from the upstream stream; stdout only
        -- tells about rate limits.
        if line.type == "rate_limit_event" then rate_limit = line.rate_limit_info end
      elseif line.type == "stream_event" then
        local e = line.event
        if e.type == "content_block_delta" and e.delta.type == "text_delta" then
          emit({ type = "text", text = e.delta.text })
        elseif e.type == "content_block_delta" and e.delta.type == "thinking_delta" then
          emit({ type = "thinking", text = e.delta.thinking })
        elseif e.type == "message_delta" then
          stop = e.delta.stop_reason or stop
        end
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
            emit({ type = "tool_call", id = block.id, name = name, input = block.input })
          end
        end
      elseif line.type == "rate_limit_event" then
        rate_limit = line.rate_limit_info
      end
    end)
    proc:close_stdin()
    proc:wait()
    -- Let the relay task finish its last read.
    for _ = 1, 500 do
      if relay.active == 0 then break end
      den.sleep(10)
    end

    if relay.rewrite_error then error("claude-code: " .. relay.rewrite_error, 0) end
    if relay.used then
      local cap = relay.capture
      if relay.status ~= 200 or not cap.complete or not cap.message then
        local detail = "status " .. tostring(relay.status or "unknown") .. ", capture "
          .. (cap.complete and "complete" or "incomplete")
        if relay.failure then detail = detail .. ", relay failure " .. relay.failure end
        if relay.denied > 0 then detail = detail .. ", native retries denied " .. relay.denied end
        local said = relay:error_text()
        if said ~= "" then
          said = said:sub(1, 500)
          if usage_credits_rejection(said) then error(billing_rejection(said), 0) end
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
      for _, block in ipairs(cap:content()) do
        if block.type == "tool_use" then
          tool_calls = tool_calls + 1
          local name = block.name:sub(1, #prefix) == prefix and block.name:sub(#prefix + 1) or block.name
          emit({ type = "tool_call", id = block.id, name = name, input = block.input })
        end
      end
      stop = cap.message.stop_reason
      relay_usage = cap.message.usage
    end

    if rate_limit and rate_limit.isUsingOverage and not flag_on(den.env("DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS")) then
      error("claude-code: the request uses overage billing (usage credits); den stops. Wait for the limit to reset, "
        .. "or set DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 to allow it.", 0)
    end

    -- error_max_turns after a tool call is the normal stop: dontAsk refused the call.
    if result.is_error and relay.denied == 0 and not (result.subtype == "error_max_turns" and tool_calls > 0) then
      error("claude-code: " .. tostring(result.result or result.subtype), 0)
    end
    local usage = relay_usage or result.usage or {}
    local window
    for _, model_usage in pairs(result.modelUsage or {}) do window = model_usage.contextWindow or window end
    emit({ type = "usage", input = usage.input_tokens or 0, output = usage.output_tokens or 0,
      cache_read = usage.cache_read_input_tokens or 0, cache_write = usage.cache_creation_input_tokens or 0,
      context_window = window })
    emit({ type = "stop", reason = stop or (tool_calls > 0 and "tool_use" or "end_turn") })
end

den.provider({
  name = "claude-code",
  context_window = 200000,
  stream = function(request, emit)
    local cleanup = {}
    local ok, err = pcall(stream_turn, request, emit, cleanup)
    for _, fn in ipairs(cleanup) do pcall(fn) end
    if not ok then error(err, 0) end
  end,
})
