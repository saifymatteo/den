-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- Provider `claude-code`: uses the Claude subscription through `claude -p`,
-- with Claude Code acting only as the model (ADR 0002). den keeps the history
-- and runs the tools. For each request:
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
-- This file runs a turn and connects the parts. Each part owns its state, and the others call its functions:
-- session (what the next request depends on), workers and relay (processes), usage (the widget), billing (the stop
-- after overage), cli (the `claude` command and the login check). rewrite, tools and wire keep no state.
-- Settings: `den --model <name>` picks the model; DEN_CLAUDE_BIN names the
-- `claude` executable (default: `claude` on PATH); DEN_CLAUDE_UPSTREAM the
-- upstream (https, or http on loopback; default https://api.anthropic.com);
-- DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 allows overage billing;
-- DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS is the time without output after which a running turn counts as hung;
-- DEN_CLAUDE_CONFIG_DIR sets CLAUDE_CONFIG_DIR for the child.
-- Setup checks (ADR 0003, ported from src/claude-cli.ts, src/index.ts): `claude auth
-- status` runs before the first spawn (a good result is cached for 60 s);
-- /claude-code-status.

local billing = require("billing")
local claude = require("claude_messages")
local cli = require("cli")
local relays = require("relay")
local rewrite = require("rewrite")
local session = require("session")
local tools = require("tools")
local usage = require("usage")
local wire = require("wire")
local workers = require("workers")

-- Raises unless the final message holds what was streamed (stream.ts finish).
local function check_streamed(content, text, thinking)
  local final_text, final_thinking = "", ""
  for _, block in ipairs(content) do
    if block.type == "text" then final_text = final_text .. block.text end
    if block.type == "thinking" then final_thinking = final_thinking .. block.thinking end
  end
  if final_text ~= text or final_thinking ~= thinking then
    error("claude-code: Claude Code final response differs from its incremental stream", 0)
  end
end

-- modelUsage is keyed by model id; the model that wrote the most is the one that answered.
-- Returns its context window and its id.
local function answered_by(model_usages)
  local window, answered, most = nil, nil, -1
  for id, model_usage in pairs(model_usages or {}) do
    local out = type(model_usage) == "table" and tonumber(model_usage.outputTokens) or 0
    if type(model_usage) == "table" and out > most then
      answered, most, window = id, out, model_usage.contextWindow or window
    end
  end
  return window, answered
end

-- Handles the reply to one request; workers.run describes `ask`, `emit` and the result.
local function play(request, ask, emit)
  local stop, tool_calls, reply_text, streamed_thinking = nil, 0, "", ""
  local rate_limit

  local function on_event(event)
    local delta = claude.delta(event)
    if not delta then return end
    if delta.type == "text" then reply_text = reply_text .. delta.text end
    if delta.type == "thinking" then streamed_thinking = streamed_thinking .. delta.text end
    emit(delta)
  end
  local function emit_tool_calls(content)
    for _, block in ipairs(content) do
      if block.type == "tool_use" then
        tool_calls = tool_calls + 1
        emit({ type = "tool_call", id = block.id, name = wire.strip_prefix(block.name), input = block.input })
      end
    end
  end
  local function on_line(line, relayed)
    if line.type == "rate_limit_event" then
      rate_limit = line.rate_limit_info
    elseif relayed then
      -- The relay reads the reply from the upstream stream; stdout only tells about rate limits.
      return
    elseif line.type == "stream_event" then
      on_event(line.event)
      if line.event.type == "message_delta" then stop = line.event.delta.stop_reason or stop end
    elseif line.type == "assistant" then
      if line.error == "authentication_failed" then
        error("claude-code: Claude Code is not logged in. Run `claude auth login`.", 0)
      elseif line.error then
        local text = line.message and line.message.content and line.message.content[1]
        error("claude-code: " .. line.error .. (text and text.text and ": " .. text.text or ""), 0)
      end
      emit_tool_calls(line.message.content or {})
    end
  end

  local result, reply, denied = ask(on_event, on_line)
  local native
  if reply then
    local content = reply.content()
    check_streamed(content, reply_text, streamed_thinking)
    emit_tool_calls(content)
    stop = reply.stop_reason
    native = session.keep(request.model, content)
  end
  usage.update(rate_limit)
  billing.after_reply(rate_limit)

  -- error_max_turns after a tool call is the normal stop: dontAsk refused the call.
  local refused_call = result.subtype == "error_max_turns" and tool_calls > 0
  if result.is_error and (denied or 0) == 0 and not refused_call then
    error("claude-code: " .. tostring(result.result or result.subtype), 0)
  end
  local used = claude.usage_event(reply and reply.usage or result.usage or {})
  used.context_window, used.model = answered_by(result.modelUsage)
  emit(used)
  if not request.model and used.model then session.set_default_model(used.model) end
  if native then session.record(request.purpose, request.model, native) end
  stop = stop or (tool_calls > 0 and "tool_use" or "end_turn")
  emit({ type = "stop", reason = stop })
  return { tool_calls = tool_calls, stop = stop, text = reply_text, native = native }
end

local function stream(request, emit)
  request.model = session.model_to_ask(request.model)
  billing.check()
  local upstream = relays.upstream()
  local prepared, native_tools = tools.prepare(request.tools)
  local lines, natives = session.lines(request.messages, request.model)
  local assistants = 0
  for _, line in ipairs(lines) do
    if line.type == "assistant" then assistants = assistants + 1 end
  end
  -- With a plan the launch holds only the first prompt and tools, so the
  -- fingerprint (and the worker) survive later changes.
  local plan = session.plan(request, prepared, native_tools, assistants)
  local first = plan or { system = request.system, tools = prepared, native_tools = native_tools }

  workers.run({
    session = session.id(),
    launch = { model = request.model, system = first.system, tools = first.tools, upstream = upstream,
      extra_body = tools.extra_body(request.model, first.native_tools, request.level) },
    lines = lines,
    beta = plan and tools.change_beta,
    rewrite = function(body)
      local rewritten, system_messages = rewrite.request(body,
        { lines = lines, natives = natives, plan = plan, system_messages = session.system_messages() })
      session.keep_system_messages(system_messages)
      return rewritten
    end,
  }, emit, function(ask, show) return play(request, ask, show) end)
end

den.on("session_start", usage.start)
den.on("session_start", session.restore)
den.on("branch", session.restore)
den.on("compact", session.drop_track)

-- Another provider hides the usage; a switch back shows it again.
den.on("model", function(e)
  if e.provider == "claude-code" then
    usage.show_last()
  else
    session.leave()
    usage.hide()
  end
end)

den.command("claude-code-status", cli.status, { description = "Show if Claude Code is installed and logged in" })

den.provider({ name = "claude-code", context_window = 200000, models = cli.models, stream = stream })
