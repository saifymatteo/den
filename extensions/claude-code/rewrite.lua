-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- rewrite: the request of Claude Code becomes the one that den sends. It keeps no state and calls no host function:
-- the same arguments give the same bytes, which the prompt cache depends on.
local wire = require("wire")
local json = den.json
local breakpoint, clone, is_block, text_block = wire.breakpoint, wire.clone, wire.is_block, wire.text_block
local rewrite = {}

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

--- Rewrites a request body: den's own user content (claude-cli.ts rewriteInitialRequest), the native content of the
--- replies, the stable native system messages, and the cache breakpoints. `history` has
---   lines: the stdin lines of the whole history; natives: the native content by assistant line;
---   system_messages: what this function returned for an earlier request of the session, if any;
---   plan: {native_tools, injections}, the tool and prompt changes, if any.
--- Returns the new body and the system messages for the next request. A body that is not a Messages request goes
--- through unchanged; a request that no longer lines up with den's history raises.
function rewrite.request(body, history)
  local ok, payload = pcall(json.decode, body)
  if not ok or type(payload) ~= "table" or type(payload.messages) ~= "table" then
    return body, history.system_messages
  end
  local messages = payload.messages
  local first = messages[1]
  if type(first) ~= "table" or first.role ~= "user" then
    error("Claude Code request is missing its initial user message", 0)
  end
  local recorded, plan = history.system_messages, history.plan
  local kept = recorded or derive_system_messages(messages)
  restore_user_content(messages, history.lines)
  restore_assistant_content(messages, history.lines, history.natives)
  if recorded then restore_system_messages(messages, recorded) end
  if plan then
    messages = inject_system_messages(messages, plan.injections)
    payload.messages = messages
    payload.tools = clone(plan.native_tools)
  end
  normalize_system_cache(payload.system)
  set_message_breakpoints(messages)
  return json.encode(payload), kept
end

return rewrite
