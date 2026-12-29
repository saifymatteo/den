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

-- Tool schemas (transcript.ts withoutNullVariant, normalizeInputSchema, prepareTools).
local function clone(value)
  if type(value) ~= "table" or value == json.null then return value end
  local copy = {}
  for k, v in pairs(value) do copy[k] = clone(v) end
  return setmetatable(copy, getmetatable(value))
end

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

local function canonical_json(value)
  if value == json.null then return "null" end
  if type(value) ~= "table" then return json.encode(value) end
  if #value > 0 or next(value) == nil then
    local parts = {}
    for i, item in ipairs(value) do parts[i] = canonical_json(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(value) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  local parts = {}
  for i, k in ipairs(keys) do parts[i] = json.encode(k) .. ":" .. canonical_json(value[k]) end
  return "{" .. table.concat(parts, ",") .. "}"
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

local function strip_prefix(name)
  return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1) or name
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

-- claude-cli.ts setReplayCacheBreakpoints: den's marks replace those of Claude Code, or a request
-- with an injected system message has 5 and the API refuses it (4 at most). Only the environment
-- message, the second one, keeps its mark. With 3 or more user messages, the
-- native system messages lose their markers and the previous queried user
-- message gets one; the final message always gets one.
local function set_message_breakpoints(messages)
  for i, message in ipairs(messages) do
    local environment = message.role == "system" and i == 2 and i < #messages
    if not environment and type(message.content) == "table" then
      for _, block in ipairs(message.content) do
        if type(block) == "table" then block.cache_control = nil end
      end
    end
  end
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

-- The recorded system messages for each den session.
local session_id = ""
local snapshots = {}

-- Rewrites a request body: den's own user content (claude-cli.ts
-- rewriteInitialRequest), the stable native system messages, and the cache
-- breakpoints. A body that is not a Messages request goes through unchanged;
-- a request that no longer lines up with den's history raises.
-- Puts the native content of each carrier back into the assistant messages,
-- matched by position (like the user messages). Claude Code may drop a signed
-- thinking block from a stdin line; the request must still hold it.
local function restore_assistant_content(messages, lines, natives)
  local canonical, native = {}, {}
  for _, line in ipairs(lines) do
    if line.type == "assistant" then canonical[#canonical + 1] = line end
  end
  for _, message in ipairs(messages) do
    if type(message) == "table" and message.role == "assistant" then native[#native + 1] = message end
  end
  if #native ~= #canonical then return end
  for i, line in ipairs(canonical) do
    if natives[line] then
      local content = clone(natives[line])
      local last = type(native[i].content) == "table" and native[i].content[#native[i].content]
      if is_block(last) and last.cache_control and #content > 0 then content[#content].cache_control = last.cache_control end
      native[i].content = content
    end
  end
end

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

-- claude-cli.ts injectNativeSystemMessages: each injection becomes a system
-- message before its assistant message; the others go to the tail.
local function inject_system_messages(messages, injections)
  local before, trailing = {}, {}
  for _, injection in ipairs(injections) do
    local message = json.decode('{"role":"system","content":[]}')
    message.content = clone(injection.blocks)
    if injection.before == nil then
      trailing[#trailing + 1] = message
    else
      before[injection.before] = before[injection.before] or {}
      table.insert(before[injection.before], message)
    end
  end
  local output, ordinal = {}, 0
  for _, message in ipairs(messages) do
    if type(message) == "table" and message.role == "assistant" then
      for _, injected in ipairs(before[ordinal] or {}) do output[#output + 1] = injected end
      before[ordinal] = nil
      ordinal = ordinal + 1
    end
    output[#output + 1] = message
  end
  if next(before) ~= nil then error("Claude Code request lost an assistant boundary needed by system history", 0) end
  for _, message in ipairs(trailing) do output[#output + 1] = message end
  return output
end

local function rewrite_request(body, lines, natives, plan)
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
  restore_assistant_content(messages, lines, natives)
  if recorded then restore_system_messages(messages, recorded) end
  if plan then
    messages = inject_system_messages(messages, plan.injections)
    payload.messages = messages
    payload.tools = clone(plan.native_tools)
  end
  normalize_system_cache(payload.system)
  set_message_breakpoints(messages)
  return json.encode(payload)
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
      local rewrote, rewritten = pcall(rewrite_request, req.body, relay.lines, relay.natives, relay.plan)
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
  -- Arms the relay for one turn (turn-relay.ts beginTurn).
  function relay:begin_turn(on_event, lines, natives, plan, pulse)
    self.pulse = pulse
    self.used, self.denied, self.error_body = false, 0, ""
    self.status, self.failure, self.rewrite_error, self.upstream_failed = nil, nil, nil, nil
    self.capture = new_capture(on_event)
    self.lines, self.natives, self.plan = lines, natives, plan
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

---------------------------------------------------------------- setup checks
local INSTALL_HINT = "Claude Code is not installed. Install it with `npm install -g @anthropic-ai/claude-code` "
  .. "or set DEN_CLAUDE_BIN to the executable."
local LOGIN_HINT = "Claude Code is installed but not logged in. Run `claude auth login`, or put "
  .. "the token from `claude setup-token` into /settings."

-- The environment of every `claude` child (src/claude-cli.ts:147-165).
local function child_environment()
  local env = {}
  for k, v in pairs(child_env) do env[k] = v end
  local dir = den.env("DEN_CLAUDE_CONFIG_DIR")
  if dir and dir ~= "" then env.CLAUDE_CONFIG_DIR = dir end
  local token = den.setting("token")
  if token ~= "" then env.CLAUDE_CODE_OAUTH_TOKEN = token end
  return env
end

local function claude_path() return den.proc.which(den.env("DEN_CLAUDE_BIN") or "claude") end

-- Windows launch (src/claude-cli.ts:415-480). den.proc.spawn starts a program
-- directly, so a .cmd/.bat shim goes through cmd.exe and a .ps1 through PowerShell.

local b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64_utf16le(text)
  local bytes = {}
  for _, code in utf8.codes(text) do
    local units = { code }
    if code > 0xFFFF then
      code = code - 0x10000
      units = { 0xD800 + (code >> 10), 0xDC00 + (code & 0x3FF) }
    end
    for _, u in ipairs(units) do
      bytes[#bytes + 1] = u & 0xFF
      bytes[#bytes + 1] = u >> 8
    end
  end
  local out = {}
  for i = 1, #bytes, 3 do
    local a, b, c = bytes[i], bytes[i + 1], bytes[i + 2]
    local n = (a << 16) | ((b or 0) << 8) | (c or 0)
    local function at(shift) local k = (n >> shift) & 63; return b64:sub(k + 1, k + 1) end
    out[#out + 1] = at(18) .. at(12) .. (b and at(6) or "=") .. (c and at(0) or "=")
  end
  return table.concat(out)
end

local function launch(path, args, env)
  if den.platform() ~= "windows" then return path, args end
  local lower = path:lower()
  if lower:match("%.cmd$") or lower:match("%.bat$") then
    -- Dart quotes each argument itself and has no verbatim mode (pi relies on Node's
    -- windowsVerbatimArguments), so den passes the parts one by one. `call` keeps the
    -- line from starting with a quote, which cmd.exe /c would strip.
    local argv = { "/d", "/c", "call", path }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    -- Dart quotes an argument with a space, but not one with `&`, and the shim of npm uses its own path without
    -- quotes. cmd.exe would run what follows such a character as a command.
    for _, a in ipairs(argv) do
      if a:find("[&|<>^%%\r\n]") then
        error("claude-code: den cannot start " .. path .. " safely: cmd.exe gives the characters & | < > ^ % a meaning "
          .. "of their own, and one is in " .. a .. ". Install the native claude.exe and set DEN_CLAUDE_BIN to it, "
          .. "or use a path without these characters.", 0)
      end
    end
    return den.env("COMSPEC") or "cmd.exe", argv
  end
  if lower:match("%.ps1$") then
    local function lit(v) return "'" .. v:gsub("'", "''") .. "'" end
    local call = { "& " .. lit(path) }
    for _, a in ipairs(args) do call[#call + 1] = lit(a) end
    local script = table.concat({ table.concat(call, " "), "$ok = $?", "if ($LASTEXITCODE) { exit $LASTEXITCODE }",
      "if (-not $ok) { exit 1 }" }, "; ")
    local shell = den.env("DEN_CLAUDE_POWERSHELL")
    if not shell or shell == "" then shell = den.proc.which("pwsh") or den.proc.which("powershell") or "powershell.exe" end
    return shell, { "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand",
      base64_utf16le(script) }
  end
  return path, args
end

-- The end of some output of `claude`, for an error text, which also goes to the event log. Lines that can name
-- the account (its email or organization) are left out.
local function tail(output)
  local lines = {}
  for line in output:gmatch("[^\r\n]+") do
    if not line:find("@", 1, true) and not line:lower():find("organization", 1, true) then lines[#lines + 1] = line end
  end
  local text = table.concat(lines, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
  if #text <= 500 then return text end
  -- Starts on a whole UTF-8 character.
  return "..." .. text:sub(-500):gsub("^[\128-\191]+", "")
end

-- Parses the `claude auth status` payload, tolerating leading noise (claude-cli.ts:201-218).
local function status_payload(stdout)
  local text = stdout:gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then return nil end
  local candidates = { text }
  local brace = text:find("{", 1, true)
  if brace and brace > 1 then candidates[2] = text:sub(brace) end
  for _, candidate in ipairs(candidates) do
    local ok, value = pcall(json.decode, candidate)
    if ok and type(value) == "table" and value ~= json.null then return value end
  end
end

-- Runs `claude auth status`. Returns {logged_in, plan, message}; message is set when not ready.
local function auth_status(path, env)
  local cmd, argv = launch(path, { "auth", "status" }, env)
  local ok, proc = pcall(den.proc.spawn, { cmd = cmd, args = argv, env = env, timeout = 30000 })
  if not ok then return { message = "Claude Code status check failed: " .. tostring(proc) } end
  local stdout, stderr, event = proc:collect()
  local payload = status_payload(stdout)
  if not payload then
    -- A launch or CLI failure must not pass for a logout.
    local output = tail(stdout)
    if output == "" then output = tail(stderr) end
    if output == "" then output = "(no output to show)" end
    return { message = "Claude Code status check failed (exit " .. tostring(event.exit)
      .. "): unexpected auth status output: " .. output }
  end
  if payload.loggedIn ~= true then return { message = LOGIN_HINT } end
  local plan = type(payload.subscriptionType) == "string" and payload.subscriptionType or nil
  return { logged_in = true, plan = plan }
end

-- A good check is kept for 60 s (claude-cli.ts:271-304).
local ready_cache = {}
local function ready_check(path, env)
  local key = table.concat({ path, den.env("PATH") or "", den.env("HOME") or den.env("USERPROFILE") or "",
    env.CLAUDE_CONFIG_DIR or "" }, "\0")
  local hit = ready_cache[key]
  if hit and hit > den.now() then return end
  local status = auth_status(path, env)
  if not status.logged_in then
    ready_cache[key] = nil
    error("claude-code: " .. status.message, 0)
  end
  ready_cache[key] = den.now() + 60000
end

den.command("claude-code-status", function()
  local path = claude_path()
  if not path then return INSTALL_HINT end
  local status = auth_status(path, child_environment())
  if not status.logged_in then return status.message end
  return "Claude Code is installed and logged in" .. (status.plan and (" (" .. status.plan .. ")") or "")
end, { description = "Show if Claude Code is installed and logged in" })

-- Asks Claude Code for the selectable models: a control `initialize` on a probe process (claude-cli.ts:317-413).
local function discover_models(path, env)
  -- With these flags Claude Code lists fewer models, and names them without the version.
  -- json.null also removes a flag that den inherits.
  env.DISABLE_TELEMETRY, env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = json.null, json.null
  local args = { "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--model",
    "default", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
    "--permission-mode", "dontAsk", "--permission-prompts", "none", "--no-session-persistence",
    "--mcp-config", '{"mcpServers":{}}' }
  local cmd, argv = launch(path, args, env)
  local proc = den.proc.spawn({ cmd = cmd, args = argv, env = env, lines = true, timeout = 20000 })
  local id = "den-models-" .. den.now()
  proc:write(json.encode({ type = "control_request", request_id = id, request = { subtype = "initialize" } }) .. "\n")
  proc:write(json.encode({ type = "user", message = { role = "user", content = { { type = "text",
    text = "model-catalog-probe" } } }, shouldQuery = false }) .. "\n")
  proc:close_stdin()
  local models, stderr = nil, {}
  while true do
    local event = proc:read()
    if event.exit ~= nil then
      if event.timed_out then error("Claude Code model discovery timed out", 0) end
      if event.exit ~= 0 then
        error("Claude Code model discovery failed" .. (#stderr > 0 and ": " .. tail(table.concat(stderr, "\n")) or ""), 0)
      end
      break
    end
    if event.stream == "stderr" then
      stderr[#stderr + 1] = event.data
    else
      local ok, line = pcall(json.decode, event.data)
      local r = ok and type(line) == "table" and line.type == "control_response" and line.response
      if type(r) == "table" and r.request_id == id and r.subtype == "success" and type(r.response) == "table"
        and type(r.response.models) == "table" then
        models = {}
        for _, m in ipairs(r.response.models) do
          if type(m) == "table" and type(m.value) == "string" and type(m.displayName) == "string"
            and type(m.description) == "string" then
            models[#models + 1] = m
          end
        end
      end
    end
  end
  if not models or #models == 0 then error("Claude Code returned no selectable models", 0) end
  return models
end

-- `initialize` gives no window, so den keeps them by resolved model id (Anthropic's models overview, 2026-12-27).
-- A model that is not here counts as 200k until its first reply reports the real window.
local model_windows = {
  ["claude-fable-5"] = 1000000, ["claude-fable-5-1"] = 1000000, ["claude-fable-5-2"] = 1000000,
  ["claude-haiku-5-5"] = 1000000,
  ["claude-opus-4-6"] = 1000000, ["claude-opus-4-7"] = 1000000, ["claude-opus-4-8"] = 1000000,
  ["claude-opus-5"] = 1000000, ["claude-opus-5-5"] = 1000000, ["claude-opus-5-6"] = 1000000,
  ["claude-sonnet-4-6"] = 1000000, ["claude-sonnet-5"] = 1000000, ["claude-sonnet-5-5"] = 1000000,
  ["claude-sonnet-5-6"] = 1000000,
}

local function model_window(m)
  if m.value:match("%[1m%]$") then return 1000000 end
  return model_windows[m.resolvedModel or m.value] or 200000
end

-- The model list of the provider (`/model`): the selectable models of Claude Code, by the full id that
-- an alias such as `opus` stands for. `default` is left out: it is one of the others.
local function list_models()
  local path = claude_path()
  if not path then error(INSTALL_HINT, 0) end
  local list, seen = {}, {}
  for _, m in ipairs(discover_models(path, child_environment())) do
    local id = m.resolvedModel or m.value
    if m.value ~= "default" and not seen[id] then
      seen[id] = true
      list[#list + 1] = { id = id, name = m.displayName, context_window = model_window(m) }
    end
  end
  return list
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
  local env = child_environment()
  local path = claude_path()
  if not path then error("claude-code: " .. INSTALL_HINT, 0) end
  ready_check(path, env)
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
  local cmd, argv = launch(path, args, env)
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
  local env = child_environment()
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

-- The Claude usage, as footer item and widget: shown while claude-code is the current provider.
local usage_info
local shown_usage

-- "2h18m", "3d4h" or "5m" until `resets_at` (epoch seconds), as pi-claude-usage.
local function time_left(resets_at)
  local minutes = math.max(0, math.ceil((resets_at * 1000 - den.now()) / 60000))
  local d, h, m = minutes // 1440, minutes % 1440 // 60, minutes % 60
  if d > 0 then return string.format("%dd%dh", d, h) end
  if h > 0 then return string.format("%dh%02dm", h, m) end
  return m .. "m"
end

-- "Claude 5h 45% ↻2h18m · 7d 90% ↻3d4h" from a rate_limit_info, and its color:
-- red from 90% or when a limit stops the account, orange from 75%; then the rows of
-- the widget, and its summary. Nil without windows. A window whose reset passed counts as 0%.
local function usage_color(percent) return percent >= 90 and "#ff5d73" or percent >= 75 and "#ff9f43" or nil end

local function format_usage(info)
  local windows = info and info.unifiedWindows
  if type(windows) ~= "table" then return nil end
  local parts, short, rows, peak = {}, {}, {}, 0
  for _, w in ipairs({ { "five_hour", "5h" }, { "seven_day", "7d" } }) do
    local window = type(windows[w[1]]) == "table" and windows[w[1]] or {}
    local percent, resets_at = tonumber(window.utilization), tonumber(window.resetsAt)
    if percent then
      percent = math.floor(percent * 100 + 0.5)
      local left = ""
      if resets_at and resets_at * 1000 <= den.now() then
        percent = 0
      elseif resets_at then
        left = " ↻" .. time_left(resets_at)
      end
      peak = math.max(peak, percent)
      parts[#parts + 1] = string.format("%s %d%%%s", w[2], percent, left)
      short[#short + 1] = string.format("%s %d%%", w[2], percent)
      rows[#rows + 1] = { label = w[2], values = { { text = percent .. "%", color = usage_color(percent) } } }
      if left ~= "" then table.insert(rows[#rows].values, (left:sub(2))) end
    end
  end
  if #parts == 0 then return nil end
  local stopped = info.status == "rejected" or info.isUsingOverage
  local color = stopped and "#ff5d73" or usage_color(peak) or "#f472b6"
  return "Claude " .. table.concat(parts, " · "), color, rows, "Claude " .. table.concat(short, " ")
end

local function show_usage_widget(color, rows, summary)
  den.ui.widget("usage", { title = "Claude usage", color = color, summary = summary, replaces = "claude-usage",
    rows = rows or {} })
end
den.on("session_start", function() if not shown_usage then show_usage_widget() end end)

-- Shows the usage of `info`; nil removes the item. The same text shows once.
local function show_usage(info)
  local text, color, rows, summary = format_usage(info)
  if text == shown_usage then return end
  shown_usage = text
  show_usage_widget(color, rows, summary)
  den.ui.status("claude-usage", text, { color = color })
end

-- Another provider hides the item; a switch back shows the last usage again.
den.on("model", function(e)
  if e.provider ~= "claude-code" then
    -- ADR 0005: signed thinking from before a switch is not replayed; the
    -- tool and prompt tracking starts again too.
    if carriers[session_id] or tracks[session_id] then den.record({ dropped = true }) end
    carriers[session_id], tracks[session_id] = nil, nil
    recorded_track = nil
    show_usage(nil)
  elseif usage_info then
    show_usage(usage_info)
  end
end)

-- After a reply on overage billing den sends nothing more until this time (ms since the epoch): the event
-- comes with the billed reply, so the next request would cost again. Without a reset time it is
-- math.huge, and /reload clears it.
local overage_until = 0

local function overage_allowed() return flag_on(den.env("DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS")) end

local function overage_error()
  local wait = "Wait for the limit to reset"
  if overage_until == math.huge then
    wait = wait .. ", then run /reload"
  elseif overage_until > den.now() then
    wait = wait .. " in " .. time_left(overage_until / 1000)
  end
  error("claude-code: the plan limit is used up, and Claude bills requests as overage (usage credits); den stops. "
    .. wait .. ", or switch to another provider with /model. To allow usage credits, put "
    .. "DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 into ~/.den/.env and run /reload.", 0)
end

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
  relay:begin_turn(function(e)
    if e.type == "content_block_delta" and e.delta.type == "text_delta" then
      out({ type = "text", text = e.delta.text })
    elseif e.type == "content_block_delta" and e.delta.type == "thinking_delta" then
      out({ type = "thinking", text = e.delta.thinking })
    end
  end, lines, natives, plan, w.pulse)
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
        local detail = tail(table.concat(stderr, "\n"))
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
      if e.type == "content_block_delta" and e.delta.type == "text_delta" then
        out({ type = "text", text = e.delta.text })
      elseif e.type == "content_block_delta" and e.delta.type == "thinking_delta" then
        out({ type = "thinking", text = e.delta.thinking })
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
    -- The final message must hold what was streamed (stream.ts finish).
    local final_text, final_thinking = "", ""
    for _, block in ipairs(cap:content()) do
      if block.type == "text" then final_text = final_text .. (block.text or "") end
      if block.type == "thinking" then final_thinking = final_thinking .. (block.thinking or "") end
    end
    if final_text ~= reply_text or final_thinking ~= streamed_thinking then
      error("claude-code: Claude Code final response differs from its incremental stream", 0)
    end
    for _, block in ipairs(cap:content()) do
      if block.type == "tool_use" then
        tool_calls = tool_calls + 1
        local name = block.name:sub(1, #prefix) == prefix and block.name:sub(#prefix + 1) or block.name
        out({ type = "tool_call", id = block.id, name = name, input = block.input })
      end
    end
    stop = cap.message.stop_reason
    relay_usage = cap.message.usage
    native = native_content(cap:content())
    record_carrier(session_id, request.model, native)
  end

  if format_usage(rate_limit) then
    usage_info = rate_limit
    show_usage(rate_limit)
  end

  if rate_limit and rate_limit.isUsingOverage and not overage_allowed() then
    local resets_at = tonumber(rate_limit.resetsAt)
    overage_until = resets_at and resets_at * 1000 or math.huge
    overage_error()
  end

  -- error_max_turns after a tool call is the normal stop: dontAsk refused the call.
  if result.is_error and relay.denied == 0 and not (result.subtype == "error_max_turns" and tool_calls > 0) then
    error("claude-code: " .. tostring(result.result or result.subtype), 0)
  end
  local usage = relay_usage or result.usage or {}
  -- modelUsage is keyed by model id; the model that wrote the most is the one that answered.
  local window, answered, most = nil, nil, -1
  for id, model_usage in pairs(result.modelUsage or {}) do
    local out = type(model_usage) == "table" and tonumber(model_usage.outputTokens) or 0
    if type(model_usage) == "table" and out > most then
      answered, most, window = id, out, model_usage.contextWindow or window
    end
  end
  emit({ type = "usage", input = usage.input_tokens or 0, output = usage.output_tokens or 0,
    cache_read = usage.cache_read_input_tokens or 0, cache_write = usage.cache_creation_input_tokens or 0,
    context_window = window, model = answered })
  if not request.model and answered then default_model = answered end
  if native then record_call(request.purpose, request.model, native) end
  stop = stop or (tool_calls > 0 and "tool_use" or "end_turn")
  emit({ type = "stop", reason = stop })
  return { tool_calls = tool_calls, stop = stop, text = reply_text, native = native }
end

local function stream_turn(request, emit)
  if request.model and request.model == default_model then request.model = nil end
  check_billing()
  if den.now() < overage_until and not overage_allowed() then overage_error() end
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
den.on("session_start", restore)
den.on("branch", restore)
-- The places of the changes count the replies, and a compaction takes replies away.
den.on("compact", function() drop_track() end)

den.provider({
  name = "claude-code",
  context_window = 200000,
  models = list_models,
  stream = function(request, emit)
    stream_turn(request, emit)
  end,
})
