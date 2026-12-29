-- http-providers: each entry of ~/.den/providers.json, and of pi's models.json, becomes a provider.
-- The file is a subset of pi's models.json:
--   {"pi": true, "providers": {"<name>": {"api", "baseUrl", "apiKey", "headers", "models"}}}
-- apiKey is "$NAME" (an environment variable) or "!command" (its trimmed stdout); a literal key is
-- rejected. Header values may use the same forms or be literal. The model list is the entry's
-- `models`, else GET <baseUrl>/models. Models with "type": "classifier" are skipped.
--
-- pi's files (ADR 0006): models.json in $PI_CODING_AGENT_DIR or ~/.pi/agent is read too, unless
-- "pi" is false. An entry in both is merged field by field, den's winning. A pi-only entry without
-- baseUrl or a supported api is skipped. The key comes from pi's auth.json first, then apiKey;
-- values from pi's files may also be "${NAME}" or literal, as in pi.
--
-- Each API is one table in `apis` with two functions:
--   list(entry)                    -> {{id, name, context_window, reasoning}, ...} from the endpoint
--   stream(entry, model, request, emit)  sends one request and emits den events
-- and two optional fields: `auth(key) -> headers` (default `authorization: Bearer <key>`) and
-- `headers`, sent unless the entry sets the same header.
-- `entry` holds name, base and headers (auth included); `fail` redacts every secret.
-- A new API adds one table; loading, keys, model lists, SSE and errors are shared.

local json = den.json
local STREAM_TIMEOUT = 10 * 60 * 1000

local function home() return den.env("HOME") or den.env("USERPROFILE") end
local function sep() return den.platform() == "windows" and "\\" or "/" end
local function config_path()
  local dir = home()
  if not dir then return nil end
  return dir .. sep() .. ".den" .. sep() .. "providers.json"
end

-- pi's agent directory, or nil.
local function pi_dir()
  local dir = den.env("PI_CODING_AGENT_DIR")
  if dir and dir ~= "" then return dir end
  local h = home()
  return h and (h .. sep() .. ".pi" .. sep() .. "agent") or nil
end

-- The decoded JSON file at `path`, or nil when it is missing or not JSON.
local function read_json(path)
  local ok, text = pcall(den.fs.read, path)
  if not ok then return nil end
  local decoded_ok, value = pcall(json.decode, text)
  return decoded_ok and value or nil
end

---------------------------------------------------------------- secrets

-- Every resolved key and header value of every entry: an upstream may echo any of them.
local secrets = {}

-- Replaces each secret value in `text` with [redacted].
local function redact(text)
  text = tostring(text)
  for _, secret in ipairs(secrets) do
    local at = 1
    -- An empty secret matches everywhere and would loop forever.
    while secret ~= "" do
      local i, j = text:find(secret, at, true)
      if not i then break end
      text = text:sub(1, i - 1) .. "[redacted]" .. text:sub(j + 1)
      at = i + 10
    end
  end
  return text
end

-- Fails the call with a message that never holds a secret. The core adds "provider <name>: ".
local function fail(message) error(redact(message), 0) end

local function run_command(command)
  local cmd, args
  if den.platform() == "windows" then
    cmd, args = den.env("COMSPEC") or "cmd.exe", { "/d", "/s", "/c", command }
  else
    cmd, args = "/bin/sh", { "-c", command }
  end
  local ok, proc = pcall(den.proc.spawn, { cmd = cmd, args = args, timeout = 30000 })
  if not ok then fail("cannot run the apiKey command") end
  local out, _, exit = proc:collect()
  if exit.exit ~= 0 then fail("the apiKey command failed with exit code " .. tostring(exit.exit)) end
  local key = out:gsub("%s+$", "")
  if key == "" then fail("the apiKey command printed nothing") end
  return key
end

-- The value of "$NAME" or "!command"; nil for anything else. `pi` adds pi's forms: "${NAME}",
-- "$$" and "$!" for a literal "$" and "!", and a literal value.
local function resolve(value, pi)
  if pi then
    if value:match("^%$%$") or value:match("^%$!") then return value:sub(2) end
    value = value:gsub("^%${([%w_]+)}$", "$%1")
  end
  local name = value:match("^%$([%w_]+)$")
  if name then
    local found = den.env(name)
    if not found or found == "" then fail("environment variable " .. name .. " is not set") end
    return found
  end
  local command = value:match("^!(.+)$")
  if command then return run_command(command) end
  if pi and value ~= "" then return value end
  return nil
end

-- Resolves the key and the headers once per entry; records each secret for redact.
local function prepare(entry)
  if entry.headers then return entry end
  local raw = entry.raw
  local headers = {}
  if type(raw.headers) == "table" then
    for k, v in pairs(raw.headers) do
      if type(v) == "string" then
        local secret = resolve(v, entry.pi)
        if secret then secrets[#secrets + 1] = secret end
        headers[k] = secret or v
      end
    end
  end
  for k, v in pairs(entry.api.headers or {}) do
    if headers[k] == nil then headers[k] = v end
  end
  local key = entry.auth
  if not key and raw.apiKey ~= nil then
    key = type(raw.apiKey) == "string" and resolve(raw.apiKey, entry.from_pi[raw.apiKey] or false)
    if not key then fail("apiKey must be $NAME or !command; a literal key is rejected") end
  end
  if key then
    secrets[#secrets + 1] = key
    for k, v in pairs(entry.api.auth and entry.api.auth(key) or { authorization = "Bearer " .. key }) do headers[k] = v end
  end
  entry.headers = headers
  return entry
end

---------------------------------------------------------------- HTTP

-- Reads the error body of a failed response and fails with its status and message.
local function upstream_error(status, body)
  local ok, decoded = pcall(json.decode, body)
  local message = ok and type(decoded) == "table" and type(decoded.error) == "table" and decoded.error.message
    or (ok and type(decoded) == "table" and type(decoded.error) == "string" and decoded.error)
    or body:sub(1, 500)
  fail("upstream status " .. status .. ": " .. tostring(message))
end

local function get_json(entry, path)
  local ok, res = pcall(den.http, { url = entry.base .. path, headers = entry.headers })
  if not ok then fail(res) end
  if res.status ~= 200 then upstream_error(res.status, res.body) end
  local decoded_ok, decoded = pcall(json.decode, res.body)
  if not decoded_ok then fail("GET " .. path .. " did not return JSON") end
  return decoded
end

-- Posts `body` and calls on_data(text) for each SSE `data:` payload except [DONE].
local function post_sse(entry, path, body, on_data)
  local headers = { ["content-type"] = "application/json", accept = "text/event-stream" }
  for k, v in pairs(entry.headers) do headers[k] = v end
  local ok, res = pcall(den.http.open, { method = "POST", url = entry.base .. path, headers = headers,
    body = json.encode(body), timeout = STREAM_TIMEOUT })
  if not ok then fail(res) end
  local read_ok, err = pcall(function()
    if res.status ~= 200 then
      local parts = {}
      while #table.concat(parts) < 65536 do
        local chunk = res:read()
        if not chunk then break end
        parts[#parts + 1] = chunk
      end
      upstream_error(res.status, table.concat(parts))
    end
    local pending = ""
    while true do
      local chunk = res:read()
      if not chunk then return end
      pending = pending .. chunk:gsub("\r", "")
      while true do
        local i, j = pending:find("\n\n", 1, true)
        if not i then break end
        local frame = pending:sub(1, i - 1)
        pending = pending:sub(j + 1)
        local data = {}
        for line in (frame .. "\n"):gmatch("([^\n]*)\n") do
          if line:sub(1, 5) == "data:" then data[#data + 1] = line:sub(6):gsub("^%s+", "") end
        end
        local text = table.concat(data, "\n")
        if text ~= "" and text ~= "[DONE]" then on_data(text) end
      end
    end
  end)
  pcall(res.close, res)
  if not read_ok then fail(err) end
end

---------------------------------------------------------------- openai-completions

local openai = {}

-- Whether a model of the endpoint list takes images, where the list tells.
local function vision_of(m)
  local input = type(m.architecture) == "table" and m.architecture.input_modalities
  for _, kind in ipairs(type(input) == "table" and input or {}) do
    if kind == "image" then return true end
  end
  return type(m.capabilities) == "table" and m.capabilities.vision == true
end

-- Window fields that OpenAI-compatible servers use in /models.
local function window_of(m)
  local w = m.context_window or m.context_length or m.max_model_len
  return math.type(w) == "integer" and w > 0 and w or nil
end

function openai.list(entry)
  local answer = get_json(entry, "/models")
  local data = type(answer) == "table" and answer.data
  if type(data) ~= "table" then fail("GET /models has no data list") end
  local models = {}
  for _, m in ipairs(data) do
    if type(m) == "table" and type(m.id) == "string" and m.type ~= "classifier" then
      models[#models + 1] = { id = m.id, context_window = window_of(m), vision = vision_of(m) }
    end
  end
  return models
end

local NO_VISION = "\n[the image is left out: this model is not known to take images; for one that does, add "
  .. '"input": ["text", "image"] to it in providers.json]'

-- den's neutral history as Chat Completions messages. A tool message holds only text, so the
-- images of tool results go into a user message after them.
local function chat_messages(request, vision)
  local out = {}
  if request.system and request.system ~= "" then out[1] = { role = "system", content = request.system } end
  for _, message in ipairs(request.messages) do
    local texts, calls, images = {}, {}, {}
    for _, block in ipairs(message.content) do
      if block.type == "text" then
        texts[#texts + 1] = block.text
      elseif block.type == "tool_call" then
        calls[#calls + 1] = { id = block.id, type = "function",
          ["function"] = { name = block.name, arguments = json.encode(block.input or {}) } }
      elseif block.type == "tool_result" then
        local content = block.content or ""
        if block.images and not vision then content = content .. NO_VISION end
        out[#out + 1] = { role = "tool", tool_call_id = block.id, content = content }
        for _, image in ipairs(vision and block.images or {}) do
          images[#images + 1] = { type = "image_url",
            image_url = { url = "data:" .. image.media_type .. ";base64,den-image:" .. image.id } }
        end
      end
    end
    if #images > 0 then
      table.insert(images, 1, { type = "text", text = "The images of the tool results above:" })
      out[#out + 1] = { role = "user", content = images }
    end
    local text = table.concat(texts)
    if message.role == "user" then
      out[#out + 1] = { role = "user", content = text }
    elseif message.role == "assistant" then
      local m = { role = "assistant", content = (text == "" and #calls > 0) and json.null or text }
      if #calls > 0 then m.tool_calls = calls end
      out[#out + 1] = m
    end
  end
  return out
end

local EFFORT = { minimal = "minimal", low = "low", medium = "medium", high = "high", xhigh = "high" }
local STOP = { stop = "end_turn", tool_calls = "tool_use", length = "max_tokens" }

function openai.stream(entry, model, request, emit)
  local body = { model = model.id, messages = chat_messages(request, model.vision), stream = true,
    stream_options = { include_usage = true } }
  if #(request.tools or {}) > 0 then
    body.tools = {}
    for i, t in ipairs(request.tools) do
      body.tools[i] = { type = "function", ["function"] = { name = t.name, description = t.description,
        parameters = t.parameters or { type = "object", properties = {} } } }
    end
  end
  -- Only a model the config marks with "reasoning": true gets an effort; others may reject it.
  if model.reasoning and EFFORT[request.level] then body.reasoning_effort = EFFORT[request.level] end

  local calls, finish, usage = {}, nil, nil
  post_sse(entry, "/chat/completions", body, function(text)
    local ok, chunk = pcall(json.decode, text)
    if not ok or type(chunk) ~= "table" then fail("bad stream chunk") end
    if chunk.error then
      fail("upstream error: " .. tostring(type(chunk.error) == "table" and chunk.error.message or chunk.error))
    end
    if type(chunk.usage) == "table" then usage = chunk.usage end
    local choice = chunk.choices and chunk.choices[1]
    if type(choice) ~= "table" then return end
    local delta = choice.delta or {}
    local thinking = delta.reasoning_content or delta.reasoning
    if type(thinking) == "string" and thinking ~= "" then emit({ type = "thinking", text = thinking }) end
    if type(delta.content) == "string" and delta.content ~= "" then emit({ type = "text", text = delta.content }) end
    for _, d in ipairs(delta.tool_calls or {}) do
      local n = (d.index or #calls) + 1
      local call = calls[n] or { arguments = {} }
      calls[n] = call
      if d.id then call.id = d.id end
      local fn = d["function"] or {}
      if fn.name then call.name = fn.name end
      if type(fn.arguments) == "string" then call.arguments[#call.arguments + 1] = fn.arguments end
    end
    if choice.finish_reason then finish = choice.finish_reason end
  end)
  if not finish then fail("the stream ended before a finish_reason") end

  for n = 1, #calls do
    local call = calls[n]
    local args = table.concat(call.arguments)
    local ok, input = pcall(json.decode, args == "" and "{}" or args)
    emit({ type = "tool_call", id = call.id, name = call.name, input = ok and type(input) == "table" and input or {} })
  end
  usage = usage or {}
  local details = type(usage.prompt_tokens_details) == "table" and usage.prompt_tokens_details or {}
  local cached = details.cached_tokens or 0
  emit({ type = "usage", input = (usage.prompt_tokens or 0) - cached, output = usage.completion_tokens or 0,
    cache_read = cached, cache_write = details.cache_write_tokens or 0, context_window = model.context_window })
  emit({ type = "stop", reason = STOP[finish] or finish })
end

---------------------------------------------------------------- anthropic-messages

-- pi's baseUrl for Anthropic has no /v1 (https://api.anthropic.com); paths add it.
local anthropic = { headers = { ["anthropic-version"] = "2023-06-01" } }

function anthropic.auth(key) return { ["x-api-key"] = key } end

function anthropic.list(entry)
  local answer = get_json(entry, "/v1/models?limit=1000")
  local data = type(answer) == "table" and answer.data
  if type(data) ~= "table" then fail("GET /v1/models has no data list") end
  local models = {}
  for _, m in ipairs(data) do
    if type(m) == "table" and type(m.id) == "string" then
      local caps = type(m.capabilities) == "table" and m.capabilities or {}
      local thinking = type(caps.thinking) == "table" and type(caps.thinking.types) == "table" and caps.thinking.types
      local adaptive = thinking and type(thinking.adaptive) == "table" and thinking.adaptive.supported == true
      models[#models + 1] = { id = m.id, name = type(m.display_name) == "string" and m.display_name or nil,
        context_window = window_of({ context_window = m.max_input_tokens }),
        max_tokens = math.type(m.max_tokens) == "integer" and m.max_tokens > 0 and m.max_tokens or nil,
        reasoning = adaptive or false }
    end
  end
  return models
end

-- JSON with sorted keys: two equal values give equal text, whatever the key order.
local function canonical(value)
  if type(value) ~= "table" or value == json.null then return json.encode(value) end
  if #value > 0 or next(value) == nil then
    local parts = {}
    for i, item in ipairs(value) do parts[i] = canonical(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(value) do keys[#keys + 1] = k end
  table.sort(keys)
  local parts = {}
  for i, k in ipairs(keys) do parts[i] = json.encode(k) .. ":" .. canonical(value[k]) end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- What den keeps of a reply: its joined text and its tool calls.
local function projection(blocks, text_type, call_type)
  local text, calls = {}, {}
  for _, b in ipairs(blocks) do
    if b.type == text_type then
      text[#text + 1] = b.text or ""
    elseif b.type == call_type then
      calls[#calls + 1] = { id = b.id, name = b.name, input = b.input or {} }
    end
  end
  return canonical({ text = table.concat(text), calls = calls })
end

-- Signed thinking (ADR 0005). Each reply's native content is kept in memory and in the session file
-- (ADR 0014), by provider and by projection. A den message replays it only on the same
-- provider and model, while its projection matches; else it replays den's
-- neutral content. A new session or a switch to another provider drops them.
local signed = {}

local function add_signed(provider, model, content)
  local pools = signed[provider] or {}
  signed[provider] = pools
  local key = projection(content, "text", "tool_use")
  pools[key] = pools[key] or {}
  table.insert(pools[key], { model = model, content = content })
end

-- Drops the content of every provider but `provider`; returns whether there was any.
local function keep_only(provider)
  local dropped = false
  for name in pairs(signed) do
    if name ~= provider then signed[name], dropped = nil, true end
  end
  return dropped
end

local function restore(event)
  signed = {}
  for _, r in ipairs(event.records or {}) do
    if r.only then keep_only(r.only) else add_signed(r.provider, r.model, r.content) end
  end
end
den.on("session_start", restore)
den.on("branch", restore)
den.on("model", function(e)
  if keep_only(e.provider) then den.record({ only = e.provider or "" }) end
end)

local function keep_signed(entry, model, content)
  local has_thinking = false
  for _, b in ipairs(content) do
    if b.type == "thinking" or b.type == "redacted_thinking" then has_thinking = true end
  end
  if not has_thinking then return end
  add_signed(entry.name, model.id, content)
  den.record({ provider = entry.name, model = model.id, content = content })
end

local EPHEMERAL = { type = "ephemeral" }

-- den's neutral history as Messages API messages. Tool results go into a user
-- message; adjacent user messages merge. The last block gets a cache breakpoint.
local function anthropic_messages(entry, model, request)
  local out = {}
  local pools, taken = signed[entry.name] or {}, {}
  local function add(role, content)
    if #content == 0 then return end
    local last = out[#out]
    if last and last.role == role and role == "user" then
      for _, b in ipairs(content) do last.content[#last.content + 1] = b end
    else
      out[#out + 1] = { role = role, content = content }
    end
  end
  for _, message in ipairs(request.messages) do
    local content = {}
    for _, block in ipairs(message.content) do
      if block.type == "text" and block.text ~= "" then
        content[#content + 1] = { type = "text", text = block.text }
      elseif block.type == "tool_call" then
        content[#content + 1] = { type = "tool_use", id = block.id, name = block.name, input = block.input or {} }
      elseif block.type == "tool_result" then
        local result = block.content or ""
        if block.images and model.vision == false then
          result = result .. NO_VISION
        elseif block.images then
          result = { { type = "text", text = result } }
          for _, image in ipairs(block.images) do
            result[#result + 1] = { type = "image",
              source = { type = "base64", media_type = image.media_type, data = "den-image:" .. image.id } }
          end
        end
        content[#content + 1] = { type = "tool_result", tool_use_id = block.id, content = result,
          is_error = block.is_error == true }
      end
    end
    if message.role == "assistant" then
      local key = projection(message.content, "text", "tool_call")
      local at = (taken[key] or 0) + 1
      local pool = pools[key]
      if pool and pool[at] and pool[at].model == model.id then
        taken[key] = at
        content = pool[at].content
      end
      add("assistant", content)
    else
      add("user", content)
    end
  end
  local last = out[#out]
  if last then
    -- A copy: a kept native block must not carry the marker into later calls.
    local blocks = {}
    for i, b in ipairs(last.content) do blocks[i] = b end
    local tail = {}
    for k, v in pairs(blocks[#blocks]) do tail[k] = v end
    tail.cache_control = EPHEMERAL
    blocks[#blocks] = tail
    out[#out] = { role = last.role, content = blocks }
  end
  return out
end

-- Thinking level to effort. `off` keeps the thinking hidden at the lowest effort:
-- Claude 5 models reject `disabled`. A model without "reasoning": true gets neither.
local ANTHROPIC_EFFORT = { off = "low", minimal = "low", low = "low", medium = "medium", high = "high",
  xhigh = "xhigh" }

function anthropic.stream(entry, model, request, emit)
  local body = { model = model.id, max_tokens = model.max_tokens or 32000, stream = true,
    messages = anthropic_messages(entry, model, request) }
  -- Breakpoint on the system prompt: it caches the tools and the system prompt.
  if request.system and request.system ~= "" then
    body.system = { { type = "text", text = request.system, cache_control = EPHEMERAL } }
  end
  if #(request.tools or {}) > 0 then
    body.tools = {}
    for i, t in ipairs(request.tools) do
      body.tools[i] = { name = t.name, description = t.description,
        input_schema = t.parameters or { type = "object", properties = {} } }
    end
  end
  local effort = model.reasoning and ANTHROPIC_EFFORT[request.level]
  if effort then
    body.output_config = { effort = effort }
    if request.level ~= "off" then body.thinking = { type = "adaptive", display = "summarized" } end
  end

  local blocks, usage, stop, done = {}, {}, nil, false
  local function add_usage(u)
    if type(u) ~= "table" then return end
    for k, v in pairs(u) do
      if math.type(v) == "integer" then usage[k] = v end
    end
  end
  post_sse(entry, "/v1/messages", body, function(text)
    local ok, event = pcall(json.decode, text)
    if not ok or type(event) ~= "table" then fail("bad stream event") end
    local kind = event.type
    if kind == "error" then
      fail("upstream error: " .. tostring(type(event.error) == "table" and event.error.message or event.error))
    elseif kind == "message_start" then
      add_usage(type(event.message) == "table" and event.message.usage)
    elseif kind == "content_block_start" then
      local b = event.content_block or {}
      local block = { type = b.type }
      if b.type == "text" then
        block.text = ""
      elseif b.type == "thinking" then
        block.thinking, block.signature = "", ""
      elseif b.type == "redacted_thinking" then
        block.data = b.data
      elseif b.type == "tool_use" then
        block.id, block.name, block.json = b.id, b.name, {}
      end
      blocks[(event.index or #blocks) + 1] = block
    elseif kind == "content_block_delta" then
      local block, d = blocks[(event.index or 0) + 1], event.delta or {}
      if not block then return end
      if d.type == "text_delta" and block.type == "text" then
        block.text = block.text .. d.text
        emit({ type = "text", text = d.text })
      elseif d.type == "thinking_delta" and block.type == "thinking" then
        block.thinking = block.thinking .. d.thinking
        emit({ type = "thinking", text = d.thinking })
      elseif d.type == "signature_delta" and block.type == "thinking" then
        block.signature = block.signature .. d.signature
      elseif d.type == "input_json_delta" and block.type == "tool_use" then
        block.json[#block.json + 1] = d.partial_json
      end
    elseif kind == "message_delta" then
      add_usage(event.usage)
      if type(event.delta) == "table" and type(event.delta.stop_reason) == "string" then
        stop = event.delta.stop_reason
      end
    elseif kind == "message_stop" then
      done = true
    end
  end)
  if not done then fail("the stream ended before message_stop") end

  local content = {}
  for i = 1, #blocks do
    local b = blocks[i]
    if b.type == "tool_use" then
      local args = table.concat(b.json)
      local ok, input = pcall(json.decode, args == "" and "{}" or args)
      b.input, b.json = ok and type(input) == "table" and input or {}, nil
      emit({ type = "tool_call", id = b.id, name = b.name, input = b.input })
    end
    if b.type == "text" or b.type == "thinking" or b.type == "redacted_thinking" or b.type == "tool_use" then
      content[#content + 1] = b
    end
  end
  keep_signed(entry, model, content)
  emit({ type = "usage", input = usage.input_tokens or 0, output = usage.output_tokens or 0,
    cache_read = usage.cache_read_input_tokens or 0, cache_write = usage.cache_creation_input_tokens or 0,
    context_window = model.context_window })
  emit({ type = "stop", reason = stop or "end_turn" })
end

local apis = { ["openai-completions"] = openai, ["anthropic-messages"] = anthropic }

local function supported()
  local names = {}
  for name in pairs(apis) do names[#names + 1] = name end
  table.sort(names)
  return table.concat(names, ", ")
end

---------------------------------------------------------------- providers

-- Whether the `input` list of a model, as in pi, holds "image"; nil without a list.
local function takes_images(input)
  if type(input) ~= "table" then return nil end
  for _, kind in ipairs(input) do
    if kind == "image" then return true end
  end
  return false
end

-- The models of an entry: its `models` list, else the endpoint list. Kept after the first call.
local function models_of(entry)
  if entry.models then return entry.models end
  local list
  if type(entry.raw.models) == "table" then
    list = {}
    for _, m in ipairs(entry.raw.models) do
      if type(m) == "table" and type(m.id) == "string" and m.type ~= "classifier" then
        list[#list + 1] = { id = m.id, name = type(m.name) == "string" and m.name or nil,
          context_window = math.type(m.contextWindow) == "integer" and m.contextWindow or nil,
          max_tokens = math.type(m.maxTokens) == "integer" and m.maxTokens > 0 and m.maxTokens or nil,
          reasoning = m.reasoning == true, vision = takes_images(m.input) }
      end
    end
  else
    list = entry.api.list(prepare(entry))
  end
  entry.models = list
  return list
end

-- The api of an entry: its own, else the one of its first model, as in pi.
local function api_name(raw)
  if type(raw.api) == "string" then return raw.api end
  local first = type(raw.models) == "table" and raw.models[1]
  return type(first) == "table" and first.api or nil
end

-- Checks the entry; fails with a clear message.
local function check(entry)
  if not entry.api then
    fail('api "' .. tostring(api_name(entry.raw)) .. '" is not supported; use ' .. supported())
  end
  if not entry.base then fail("baseUrl must be an http(s) URL") end
  return prepare(entry)
end

-- `extra` (pi only): from_pi, the set of values that came from pi's file; auth, the key from auth.json.
local function register(name, raw, extra)
  extra = extra or {}
  local base = type(raw.baseUrl) == "string" and raw.baseUrl:match("^https?://") and raw.baseUrl:gsub("/+$", "")
  local entry = { name = name, raw = raw, api = apis[api_name(raw)], base = base or nil,
    from_pi = extra.from_pi or {}, pi = extra.pi or false, auth = extra.auth }
  if entry.auth then secrets[#secrets + 1] = entry.auth end
  -- A static list gives the window of the default model before any call.
  local first = type(raw.models) == "table" and raw.models[1]
  den.provider({
    name = name,
    context_window = type(first) == "table" and math.type(first.contextWindow) == "integer" and first.contextWindow
      or 128000,
    models = function()
      check(entry)
      return models_of(entry)
    end,
    stream = function(request, emit)
      check(entry)
      local list = models_of(entry)
      local model = list[1]
      if request.model then
        model = { id = request.model }
        for _, m in ipairs(list) do
          if m.id == request.model then model = m end
        end
      end
      if not model then fail("no model: the entry lists none, and the endpoint has none") end
      entry.api.stream(entry, model, request, emit)
    end,
  })
end

local problem

-- The key of `name` in pi's auth.json: an api key, or an OAuth access token that has not expired.
local function pi_key(auth, name)
  local cred = type(auth) == "table" and auth[name]
  if type(cred) ~= "table" then return nil end
  if type(cred.key) == "string" and cred.key ~= "" then return cred.key end
  local expired = math.type(cred.expires) and cred.expires <= den.now()
  if type(cred.access) == "string" and cred.access ~= "" and not expired then return cred.access end
  return nil
end

local function load()
  local path = config_path()
  local config = { providers = {} }
  if path then
    local ok, text = pcall(den.fs.read, path)
    if ok then
      local decoded_ok, decoded = pcall(json.decode, text)
      if not decoded_ok or type(decoded) ~= "table" or type(decoded.providers) ~= "table" then
        problem = "cannot read " .. path .. ": expected {\"providers\": {...}}"
        return
      end
      config = decoded
    end
  end

  local pi_models, auth = {}, nil
  local dir = config.pi ~= false and pi_dir()
  if dir then
    local models = read_json(dir .. sep() .. "models.json")
    if type(models) == "table" and type(models.providers) == "table" then pi_models = models.providers end
    if next(pi_models) then auth = read_json(dir .. sep() .. "auth.json") end
  end

  local names, seen = {}, {}
  for _, list in ipairs({ config.providers, pi_models }) do
    for name in pairs(list) do
      if not seen[name] then names[#names + 1], seen[name] = name, true end
    end
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local own, pi = config.providers[name], pi_models[name]
    if own ~= nil and type(own) ~= "table" then
      problem = "provider " .. name .. " is not an object"
    elseif type(pi) ~= "table" then
      local registered, err = pcall(register, name, own)
      if not registered then problem = name .. ": " .. tostring(err) end
    else
      -- Merged field by field; den's file wins. Values from pi's file follow pi's rules.
      local raw, from_pi = {}, {}
      for k, v in pairs(pi) do
        raw[k] = v
        if type(v) == "string" then from_pi[v] = true end
      end
      for k, v in pairs(own or {}) do
        raw[k] = v
        if type(v) == "string" then from_pi[v] = nil end
      end
      local usable = type(raw.baseUrl) == "string" and apis[api_name(raw)] ~= nil
      if own or usable then
        -- Header values may come from either file; pi's rules hold for every header of a merged entry.
        local registered, err = pcall(register, name, raw,
          { from_pi = from_pi, pi = own == nil or own.headers == nil, auth = pi_key(auth, name) })
        if not registered then problem = name .. ": " .. tostring(err) end
      end
    end
  end
end
load()

-- Status items do not serve while the extension loads; show a load problem at the start.
den.on("session_start", function()
  if problem then den.ui.status("http-providers", problem, { color = "#ff5d73" }) end
end)
