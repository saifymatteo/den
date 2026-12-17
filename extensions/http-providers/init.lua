-- http-providers: each entry of ~/.den/providers.json becomes a provider.
-- The file is a subset of pi's models.json:
--   {"providers": {"<name>": {"api", "baseUrl", "apiKey", "headers", "models"}}}
-- apiKey is "$NAME" (an environment variable) or "!command" (its trimmed stdout); a literal key is
-- rejected. Header values may use the same forms or be literal. The model list is the entry's
-- `models`, else GET <baseUrl>/models. Models with "type": "classifier" are skipped.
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
local function config_path()
  local dir = home()
  if not dir then return nil end
  return dir .. (den.platform() == "windows" and "\\" or "/") .. ".den" .. (den.platform() == "windows" and "\\" or "/")
    .. "providers.json"
end

---------------------------------------------------------------- secrets

-- Every resolved key and header value of every entry: an upstream may echo any of them.
local secrets = {}

-- Replaces each secret value in `text` with [redacted].
local function redact(text)
  text = tostring(text)
  for _, secret in ipairs(secrets) do
    local at = 1
    while true do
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
  return (out:gsub("%s+$", ""))
end

-- The value of "$NAME" or "!command"; nil for anything else.
local function resolve(value)
  local name = value:match("^%$([%w_]+)$")
  if name then
    local found = den.env(name)
    if not found or found == "" then fail("environment variable " .. name .. " is not set") end
    return found
  end
  local command = value:match("^!(.+)$")
  if command then return run_command(command) end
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
        local secret = resolve(v)
        if secret then secrets[#secrets + 1] = secret end
        headers[k] = secret or v
      end
    end
  end
  for k, v in pairs(entry.api.headers or {}) do
    if headers[k] == nil then headers[k] = v end
  end
  if raw.apiKey ~= nil then
    local key = type(raw.apiKey) == "string" and resolve(raw.apiKey)
    if not key then fail("apiKey must be $NAME or !command; a literal key is rejected") end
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
      models[#models + 1] = { id = m.id, context_window = window_of(m) }
    end
  end
  return models
end

-- den's neutral history as Chat Completions messages.
local function chat_messages(request)
  local out = {}
  if request.system and request.system ~= "" then out[1] = { role = "system", content = request.system } end
  for _, message in ipairs(request.messages) do
    local texts, calls = {}, {}
    for _, block in ipairs(message.content) do
      if block.type == "text" then
        texts[#texts + 1] = block.text
      elseif block.type == "tool_call" then
        calls[#calls + 1] = { id = block.id, type = "function",
          ["function"] = { name = block.name, arguments = json.encode(block.input or {}) } }
      elseif block.type == "tool_result" then
        out[#out + 1] = { role = "tool", tool_call_id = block.id, content = block.content or "" }
      end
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
  local body = { model = model.id, messages = chat_messages(request), stream = true,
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

local apis = { ["openai-completions"] = openai }

local function supported()
  local names = {}
  for name in pairs(apis) do names[#names + 1] = name end
  table.sort(names)
  return table.concat(names, ", ")
end

---------------------------------------------------------------- providers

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
          reasoning = m.reasoning == true }
      end
    end
  else
    list = entry.api.list(prepare(entry))
  end
  entry.models = list
  return list
end

-- Checks the entry; fails with a clear message.
local function check(entry)
  if not entry.api then
    fail('api "' .. tostring(entry.raw.api) .. '" is not supported; use ' .. supported())
  end
  if not entry.base then fail("baseUrl must be an http(s) URL") end
  return prepare(entry)
end

local function register(name, raw)
  local base = type(raw.baseUrl) == "string" and raw.baseUrl:match("^https?://") and raw.baseUrl:gsub("/+$", "")
  local entry = { name = name, raw = raw, api = apis[raw.api], base = base or nil }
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
local function load()
  local path = config_path()
  if not path then return end
  local ok, text = pcall(den.fs.read, path)
  if not ok then return end -- no file: no endpoints
  local decoded_ok, config = pcall(json.decode, text)
  if not decoded_ok or type(config) ~= "table" or type(config.providers) ~= "table" then
    problem = "cannot read " .. path .. ": expected {\"providers\": {...}}"
    return
  end
  local names = {}
  for name in pairs(config.providers) do names[#names + 1] = name end
  table.sort(names)
  for _, name in ipairs(names) do
    local raw = config.providers[name]
    if type(raw) ~= "table" then
      problem = "provider " .. name .. " is not an object"
    else
      local registered, err = pcall(register, name, raw)
      if not registered then problem = name .. ": " .. tostring(err) end
    end
  end
end
load()

-- Status items do not serve while the extension loads; show a load problem at the start.
den.on("session_start", function()
  if problem then den.ui.status("http-providers", problem) end
end)
