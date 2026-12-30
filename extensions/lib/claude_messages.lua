-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- claude_messages: collects one reply of the Anthropic Messages API from its stream (turn-relay.ts AnthropicCapture).
-- What a provider sends (thinking levels, cache breakpoints) and which error it raises stays in the provider.
local json = den.json
local messages = {}

-- The fields of each kind of block that a replay needs, with the value of one that the stream leaves out.
local fields = {
  text = { text = "" },
  thinking = { thinking = "", signature = "" },
  redacted_thinking = { data = "" },
  tool_use = { id = false, name = false, input = {} },
}

--- The den event for the text or thinking that a stream event adds, else nil.
function messages.delta(event)
  local d = event.type == "content_block_delta" and event.delta or {}
  if d.type == "text_delta" then return { type = "text", text = d.text } end
  if d.type == "thinking_delta" then return { type = "thinking", text = d.thinking } end
end

--- The den event for a usage of the API.
function messages.usage_event(usage)
  return { type = "usage", input = usage.input_tokens or 0, output = usage.output_tokens or 0,
    cache_read = usage.cache_read_input_tokens or 0, cache_write = usage.cache_creation_input_tokens or 0 }
end

--- Collects one reply. Give `apply` each decoded event of the stream; then read:
--- usage, stop_reason; stopped: `message_stop` came; complete: it came, and nothing is missing;
--- error: the `error` of an error event; bad_input: why the input of a finished tool call is not JSON.
function messages.capture()
  local c = { usage = {}, stopped = false, complete = false }
  local blocks, inputs, started = {}, {}, false

  local function add_usage(usage)
    for k, v in pairs(type(usage) == "table" and usage or {}) do
      if math.type(v) == "integer" then c.usage[k] = v end
    end
  end

  -- Decodes the input of the tool call `i`; returns the problem when it is not a JSON object.
  local function finish_input(i)
    if not inputs[i] then return nil end
    local text = table.concat(inputs[i])
    local ok, input = pcall(json.decode, text:find("%S") and text or "{}")
    if not ok then return input end
    if type(input) ~= "table" then return "json: the input is not an object" end
    blocks[i].input, inputs[i] = input, nil
  end

  function c.apply(e)
    if e.type == "message_start" then
      local message = type(e.message) == "table" and e.message or {}
      started, c.stop_reason = true, message.stop_reason
      add_usage(message.usage)
    elseif e.type == "content_block_start" then
      local from = e.content_block or {}
      local block = { type = from.type }
      for name, default in pairs(fields[from.type] or {}) do block[name] = from[name] or default or nil end
      blocks[(e.index or #blocks) + 1] = block
    elseif e.type == "content_block_delta" then
      local i, d = (e.index or 0) + 1, e.delta or {}
      local block = blocks[i]
      if not block then return end
      if d.type == "text_delta" and block.type == "text" then block.text = block.text .. d.text
      elseif d.type == "thinking_delta" and block.type == "thinking" then block.thinking = block.thinking .. d.thinking
      elseif d.type == "signature_delta" and block.type == "thinking" then block.signature = block.signature .. d.signature
      elseif d.type == "input_json_delta" and block.type == "tool_use" then
        inputs[i] = inputs[i] or {}
        table.insert(inputs[i], d.partial_json)
      end
    elseif e.type == "content_block_stop" then
      c.bad_input = finish_input((e.index or 0) + 1) or c.bad_input
    elseif e.type == "message_delta" then
      add_usage(e.usage)
      local stop = type(e.delta) == "table" and e.delta.stop_reason
      if type(stop) == "string" then c.stop_reason = stop end
    elseif e.type == "message_stop" then
      c.stopped = true
      c.complete = started and c.stop_reason ~= nil and next(inputs) == nil
    elseif e.type == "error" then
      c.error = e.error or {}
    end
  end

  --- The blocks as plain tables with the fields of the API, without kinds that den does not know.
  --- A tool input that is not a JSON object is {}.
  function c.content()
    local content = {}
    for i, block in ipairs(blocks) do
      finish_input(i)
      if fields[block.type] then content[#content + 1] = block end
    end
    return content
  end

  return c
end

return messages
