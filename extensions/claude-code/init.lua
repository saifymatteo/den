-- Provider `claude-code`: uses the Claude subscription through `claude -p`,
-- with Claude Code acting only as the model (ADR 0002). den keeps the history
-- and runs the tools. Each request starts one `claude` process:
-- 1. den's tools reach the model through an inert SDK MCP server named "den",
--    served over the same stdin and stdout as `control_request` lines.
-- 2. The history goes to stdin as zero-turn lines (`shouldQuery: false`); the
--    last user line starts the one real model call.
-- 3. A tool call is refused by `--permission-mode dontAsk`; den maps the
--    `tool_use` block to a den tool call and drops the denial.
-- Settings: `den --model <name>` picks the model; DEN_CLAUDE_BIN names the
-- `claude` executable (default: `claude` on PATH).

local json = den.json
local prefix = "mcp__den__"

-- Variables that switch Claude Code away from the subscription billing.
local billing_switches = { "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK",
  "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY" }

local child_env = {
  ANTHROPIC_API_KEY = json.null,
  CLAUDE_CODE_DISABLE_AUTO_MEMORY = "1",
  CLAUDE_CODE_DISABLE_CLAUDE_MDS = "1",
  DISABLE_AUTO_COMPACT = "1",
  CLAUDE_CODE_MAX_RETRIES = "0",
  DISABLE_TELEMETRY = "1",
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
  for _, name in ipairs(billing_switches) do
    local value = den.env(name)
    if value and value ~= "" then
      error("claude-code: " .. name .. " is set; it changes the billing away from the Claude subscription. Unset it.", 0)
    end
  end
end

local function start(model, system)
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
  return den.proc.spawn({ cmd = path, args = args, env = child_env, lines = true })
end

den.provider({
  name = "claude-code",
  context_window = 200000,
  stream = function(request, emit)
    check_billing()
    local proc = start(request.model, request.system)
    local stderr = {}
    local function send(value) proc:write(json.encode(value) .. "\n") end
    local function fail(message)
      proc:kill()
      error("claude-code: " .. message, 0)
    end

    -- Reads stdout to the next `result`; answers control requests and passes
    -- the other lines to on_line. Returns the result.
    local function pump(on_line)
      while true do
        local event = proc:read()
        if event.exit ~= nil then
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
    local lines = history_lines(request.messages)
    local last_user = 0
    for i, line in ipairs(lines) do
      if line.type == "user" then last_user = i end
    end
    if last_user == 0 then fail("the history has no user message") end
    -- Claude Code marks only the newest message for the prompt cache, so a
    -- replayed history is never a cached prefix. Mark the previous user line
    -- too (#26). The ttl must match Claude Code's own 1h marker.
    for i = last_user - 1, 1, -1 do
      if lines[i].type == "user" then
        local content = lines[i].message.content
        content[#content].cache_control = { type = "ephemeral", ttl = "1h" }
        break
      end
    end
    for i = 1, last_user - 1 do
      local line = lines[i]
      if line.type == "user" then line.shouldQuery = false end
      send(line)
      if line.type == "user" then pump() end
    end
    send(lines[last_user])

    local stop, tool_calls = nil, 0
    local result = pump(function(line)
      if line.type == "stream_event" then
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
      elseif line.type == "rate_limit_event" and line.rate_limit_info and line.rate_limit_info.isUsingOverage then
        fail("the request uses overage billing; den stops. Wait for the limit to reset.")
      end
    end)
    proc:close_stdin()
    proc:wait()

    -- error_max_turns after a tool call is the normal stop: dontAsk refused the call.
    if result.is_error and not (result.subtype == "error_max_turns" and tool_calls > 0) then
      error("claude-code: " .. tostring(result.result or result.subtype), 0)
    end
    local usage = result.usage or {}
    local window
    for _, model_usage in pairs(result.modelUsage or {}) do window = model_usage.contextWindow or window end
    emit({ type = "usage", input = usage.input_tokens or 0, output = usage.output_tokens or 0,
      cache_read = usage.cache_read_input_tokens or 0, cache_write = usage.cache_creation_input_tokens or 0,
      context_window = window })
    emit({ type = "stop", reason = stop or (tool_calls > 0 and "tool_use" or "end_turn") })
  end,
})
