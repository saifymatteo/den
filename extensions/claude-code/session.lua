-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- session: what the running den session needs to send the same start of a request again. It owns the native content of
-- the replies, the changes of the tools and the prompt, the system messages of Claude Code, the default model, and
-- the records of all that in the session file.
local tools = require("tools")
local wire = require("wire")
local json = den.json
local prefix, clone, canonical_json = wire.prefix, wire.clone, wire.canonical_json
local session = {}

-- Of the running session; `restore` starts it anew.
-- id: from the event session_start.
-- carriers: by projection, a list of {model, content}, see `add_carrier`. Nil when there are none.
-- track: the prompt and the tools of its calls, see `plan`.
-- system_messages: the text that rewrite.request returned for its first request.
local current = { id = "" }

-- The model that answers with no --model. The core pins it as the session
-- model after the first reply; a request for it then counts as no model, so
-- the warm process and the tool handling stay as they were.
local default_model

-- What the session file has already: track (its state as text), system_messages, default_model.
local recorded = {}

local function native_tool_id(id)
  return (tostring(id):gsub("[^%w_%-]", "_"):sub(1, 64))
end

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
local function native_projection(content) return projection_key(content, wire.strip_prefix) end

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

-- Signed thinking (transcript.ts assistantProjection, replayCarrier, assistantContent). The relay's captured message
-- is the native assistant content. It is kept as a carrier under its projection: the joined text and the tool calls,
-- as den sees them. den's own message replays the native content only while its projection is the same; otherwise it
-- replays den's content, without thinking.
local function add_carrier(model, content)
  local key = native_projection(content)
  current.carriers = current.carriers or {}
  current.carriers[key] = current.carriers[key] or {}
  table.insert(current.carriers[key], { model = model or json.null, content = content })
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

--- den messages to stdin lines: adjacent user and tool messages merge into one
--- user line; tool names get the MCP prefix. The second result maps an assistant
--- line to the native content of its carrier, where one matches.
function session.lines(messages, model)
  local lines, natives = {}, {}
  local pools, taken = current.carriers or {}, {}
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

local function reference_block(kind, name)
  local block = json.decode('{"type":"tool_addition","tool":{"type":"tool_reference","name":""}}')
  block.type, block.tool.name = kind, prefix .. name
  return block
end

--- Tool and system prompt changes (transcript.ts prepareNativeTranscript). den has
--- no system messages in its history, so the session tracks the prompt and the
--- tool list of each call. A change first seen in a call that holds N assistant
--- messages sits before assistant N: it is the system message that comes after
--- assistant N-1. The result is a plan, or nil when this call falls back to the
--- current prompt and tools (no support for the beta, no tools in the first call,
--- a redefined tool). A fallback stays for the session.
--- The plan: system and tools for the launch, native_tools and injections for the request.
function session.plan(request, prepared, native_tools, assistants)
  if request.purpose == "compact" then return nil end
  if not tools.supports_changes(request.model) then
    current.track = nil
    return nil
  end
  local t = current.track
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
    current.track = t
  elseif not t.fallback then
    local blocks, now, names = {}, {}, {}
    if system ~= t.system then
      blocks[1] = wire.text_block("The system prompt changed. The new system prompt:\n\n" .. system)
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

  local sent = {}
  for _, tool in ipairs(t.initial) do sent[#sent + 1] = clone(t.native[tool.name]) end
  sent[#sent].cache_control = wire.breakpoint()
  sent[#sent + 1] = tools.deferred_placeholder()
  for _, name in ipairs(t.declared) do
    if not t.initial_set[name] then
      local tool = clone(t.native[name])
      tool.defer_loading = true
      sent[#sent + 1] = tool
    end
  end
  local injections = {}
  for i, delta in ipairs(t.deltas) do
    injections[i] = { before = delta.before < assistants and delta.before or nil, blocks = delta.blocks }
  end
  return { system = t.initial_system, tools = t.initial, native_tools = sent, injections = injections }
end

--- The id of the session, or "" before the first one.
function session.id() return current.id end

--- The model to ask for: nil when `model` is the one that answers without --model.
function session.model_to_ask(model)
  if model ~= default_model then return model end
end

--- Takes the model that answered a request without a model.
function session.set_default_model(model) default_model = model end

--- What rewrite.request returned for the first request, if there was one.
function session.system_messages() return current.system_messages end
function session.keep_system_messages(text) current.system_messages = text end

--- Keeps the captured blocks of a reply for the next requests. Returns them as the wire carries them.
function session.keep(model, blocks)
  local content = native_content(blocks)
  add_carrier(model, content)
  return content
end

local function track_state()
  local t = current.track
  return t and #t.deltas .. tostring(t.fallback)
end

--- What the prompt cache depends on: the signed thinking, the tool and prompt changes, the system messages of
--- Claude Code and whether the model is its default. Without them the next request has other bytes, and the
--- whole context is written to the cache again. So each call records what is new, as pi does (ADR 0014).
function session.record(purpose, model, content)
  if purpose == "compact" then return end
  local t, state = current.track, track_state()
  local data = { model = model, content = content }
  if state ~= recorded.track then data.track, data.no_track = t, t == nil or nil end
  if current.system_messages ~= recorded.system_messages then data.snapshot = current.system_messages end
  if default_model ~= recorded.default_model then data.default_model = default_model end
  recorded = { track = state, system_messages = current.system_messages, default_model = default_model }
  den.record(data)
end

--- Forgets the tools and prompts so far; the next call starts from those it has. For a compaction: the places of the
--- changes count the replies, and it takes replies away.
function session.drop_track()
  if not current.track then return end
  current.track = nil
  if recorded.track then den.record({ no_track = true }) end
  recorded.track = nil
end

--- Forgets the signed thinking and the changes at a switch to another provider: what came before it is not replayed
--- (ADR 0005).
function session.leave()
  if current.carriers or current.track then den.record({ dropped = true }) end
  current.carriers, current.track, recorded.track = nil, nil, nil
end

--- Starts from the records of the session file, at the events session_start and branch.
function session.restore(event)
  current = { id = event.session_id or "" }
  local track
  for _, r in ipairs(event.records or {}) do
    if r.dropped then current.carriers = nil end
    if r.dropped or r.no_track then track = nil end
    if r.content then add_carrier(r.model, r.content) end
    track = r.track or track
    current.system_messages = r.snapshot or current.system_messages
    default_model = r.default_model or default_model
  end
  -- An empty list decodes as an empty object, which cannot grow as a list.
  if track and #track.deltas == 0 then track.deltas = {} end
  if track and #track.initial == 0 then track = nil end
  current.track = track
  recorded = { track = track_state(), system_messages = current.system_messages, default_model = default_model }
end

return session
