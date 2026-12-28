-- Scripted fake provider for tests. DEN_ECHO_SCRIPT names a JSON file with a
-- list of replies; model call N plays reply N, where N counts the assistant
-- messages already in the history (so a resumed session continues the script).
-- Reply: {thinking = "...", text = "...", tool_calls = {{id, name, input}}, usage = {...}, stop = "..."}.
-- usage.model names the model that answered; with no model set, the core pins it.
-- A summary request (purpose "compact") does not use the script. Its answer is
-- "[echo: R replies] Summary of N messages.", and R counts the summarized replies, so
-- the script continues at the right reply after a compaction.

-- Only a test sets the variable; other users should not see a provider that cannot answer.
local path = den.env("DEN_ECHO_SCRIPT")
if not path or path == "" then return end

local function script()
  return den.json.decode(den.fs.read(path))
end

den.provider({
  name = "echo",
  context_window = 200000,
  stream = function(request, emit)
    local replies = 0
    for _, message in ipairs(request.messages) do
      if message.role == "assistant" then replies = replies + 1 end
      for _, block in ipairs(message.content) do
        replies = replies + tonumber((block.text or ""):match("%[echo: (%d+) replies%]") or 0)
      end
    end
    if request.purpose == "compact" then
      emit({ type = "text", text = "[echo: " .. replies .. " replies] Summary of " .. #request.messages .. " messages." })
      return
    end
    local n = replies + 1
    local reply = script()[n]
    if not reply then error("echo: the script has no reply " .. n, 0) end
    if reply.thinking then emit({ type = "thinking", text = reply.thinking }) end
    -- Stream the text word by word so clients see deltas.
    for chunk in (reply.text or ""):gmatch("%S+%s*") do emit({ type = "text", text = chunk }) end
    for _, call in ipairs(reply.tool_calls or {}) do
      emit({ type = "tool_call", id = call.id, name = call.name, input = call.input })
    end
    local usage = reply.usage or {}
    emit({ type = "usage", input = usage.input or 0, output = usage.output or 0,
      cache_read = usage.cache_read or 0, cache_write = usage.cache_write or 0, model = usage.model })
    emit({ type = "stop", reason = reply.stop or (reply.tool_calls and "tool_use" or "end_turn") })
  end,
})
