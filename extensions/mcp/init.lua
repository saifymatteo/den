-- Bundled `mcp` extension: tools of Model Context Protocol servers, as `mcp__<server>__<tool>`.
-- Servers stand in <data dir>/mcp.json, in the format of other clients: {"mcpServers": {name: entry}}.
--   stdio: command, args, env, cwd.   HTTP: url, headers.
--   Both: enabled, timeout (seconds), description (one line for the model), direct.
-- `env` and `headers` values may hold ${NAME}, or be one "!command".
-- /mcp shows the servers as a list, whose keys turn one on or off and restart it. /mcp on|off|restart <server> too.
--
-- The tools are deferred (ADR 0040), except those of a server with `direct`. So while the model has a tool that finds
-- them, such as `codemode`, the system prompt has one line for each server in place of its tools.
--
-- Two kinds of server exist. A modern one (protocol 2026-07-28) has no handshake: each request names
-- its version in `_meta`. A legacy one (2025-11-25 and before) wants `initialize` first. den asks with
-- `server/discover` and takes any answer but a modern one for a legacy server.
-- Not supported: OAuth, the old SSE transport, resources, prompts, and images in results.

local json = den.json
local mask = require("den.mask")
local paths = require("den.paths")
local sse = require("den.sse")
local cut = require("den.text")
local MODERN = "2026-07-28"
local LEGACY = "2025-11-25"
local legacy_versions = { ["2025-11-25"] = true, ["2025-06-18"] = true, ["2025-03-26"] = true, ["2024-11-05"] = true }
local PROBE_TIMEOUT = 3000
-- The first start of an `npx` or `uvx` server downloads it.
local CONNECT_TIMEOUT = 120000
local TURN_WAIT = 10000
-- How long a call, or a lookup in one server, waits for its start.
local CALL_WAIT = 60000
local EXIT_WAIT = 500
-- claude-code refuses a longer name, and one bad name fails the whole turn.
local MAX_NAME = 50
local MAX_RESULT = 50 * 1024
-- A script filters a long result, and JSON with an end cut off is of no use to it. Lua has 64 MB for all.
local MAX_SCRIPT_RESULT = 4 * 1024 * 1024
local MAX_DESCRIPTION = 300

local windows = den.platform() == "windows"
local servers, order = {}, {}
local config_problem, data_dir, interactive
local allowed -- the names of --tools; nil: all

local function fail(message) error(message, 0) end

-- The list of /mcp shows each state, when it is open.
local function set_state(s, state)
  s.state = state
  den.ui.list_changed("mcp")
end

---------------------------------------------------------------- values
local function expand_home(text)
  local home = text:match("^~[/\\]") and paths.home()
  return home and home .. text:sub(2) or text
end

local function run_command(command)
  local cmd, args = "/bin/sh", { "-c", command }
  if windows then cmd, args = den.env("COMSPEC") or "cmd.exe", { "/d", "/s", "/c", command } end
  local out, _, exit = den.proc.spawn({ cmd = cmd, args = args, timeout = 30000, background = true }):collect()
  if exit.exit ~= 0 then fail("a !command of the config failed with exit code " .. tostring(exit.exit)) end
  return (out:gsub("%s+$", ""))
end

local function resolve(value)
  if type(value) ~= "string" then return tostring(value) end
  local command = value:match("^!(.+)$")
  if command then return run_command(command) end
  local out, from = {}, 1
  -- No gsub with a function: den.env yields, and Lua cannot yield inside gsub.
  while true do
    local i, j, name = value:find("%${([%w_]+)}", from)
    if not i then return table.concat(out) .. value:sub(from) end
    out[#out + 1] = value:sub(from, i - 1)
    out[#out + 1] = den.env(name) or fail("environment variable " .. name .. " is not set")
    from = j + 1
  end
end

-- An error text for the user: without the place in this file, and without a header value or its part after a
-- word such as "Bearer". A value under 6 bytes is hardly a secret, and would hide parts of other words.
local function clean(s, err)
  local text = tostring(err):gsub("^mcp:%d+: ", "")
  local secrets = {}
  for _, value in pairs(s.headers or {}) do
    for _, secret in ipairs({ value, value:match("^%S+%s+(.+)$") }) do
      if #secret >= 6 then secrets[#secrets + 1] = secret end
    end
  end
  return mask.hide(text, secrets)
end

---------------------------------------------------------------- messages
local function meta()
  return {
    ["io.modelcontextprotocol/protocolVersion"] = MODERN,
    ["io.modelcontextprotocol/clientInfo"] = { name = "den", version = "1" },
    ["io.modelcontextprotocol/clientCapabilities"] = {},
  }
end

-- A request of the era of the server; `modern` overrides it for the probe.
local function request_of(s, method, params, modern)
  s.last_id = (s.last_id or 0) + 1
  params = params or {}
  if modern or s.era == "modern" then params._meta = meta() end
  return { jsonrpc = "2.0", id = s.last_id, method = method, params = params }
end

local refresh, send

-- A message that is no answer: a request of a legacy server, or a notification.
local function on_message(s, message)
  if message.method == "notifications/tools/list_changed" then
    den.task(function()
      pcall(refresh, s)
      den.ui.list_changed("mcp")
    end)
  elseif message.method and message.id ~= nil then
    local reply = { jsonrpc = "2.0", id = message.id }
    if message.method == "ping" then
      reply.result = {}
    else
      reply.error = { code = -32601, message = "den does not support " .. tostring(message.method) }
    end
    den.task(function() pcall(send, s, reply) end)
  end
end

---------------------------------------------------------------- stdio
local function open_stdio(s)
  local c = s.config
  local env, args = {}, {}
  for name, value in pairs(c.env or {}) do env[name] = resolve(value) end
  for i, value in ipairs(c.args or {}) do args[i] = expand_home(tostring(value)) end
  local proc = den.proc.spawn({ cmd = expand_home(c.command), args = #args > 0 and args or nil, env = env,
    cwd = c.cwd and expand_home(c.cwd), lines = true, background = true })
  local conn = { proc = proc, replies = {}, stderr = "" }
  s.conn = conn
  den.task(function()
    while true do
      local event = proc:read()
      if event.exit ~= nil then
        conn.exit = event.exit
        if s.conn == conn and s.state == "on" then set_state(s, "stopped") end
        return
      elseif event.stream == "stderr" then
        conn.stderr = (conn.stderr .. event.data .. "\n"):sub(-1000)
      else
        -- Some servers print other text to stdout; it is no message.
        local ok, message = pcall(json.decode, event.data)
        if ok and type(message) == "table" then
          if message.method == nil and message.id ~= nil then
            conn.replies[message.id] = message
          else
            on_message(s, message)
          end
        end
      end
    end
  end)
end

-- Waits for the answer to one of `ids`; returns it with its id, or nil after `timeout`.
local function wait(s, ids, timeout, in_turn)
  local conn, deadline, pause = s.conn, den.now() + timeout, 2
  while true do
    for _, id in ipairs(ids) do
      local reply = conn.replies[id]
      conn.replies[id] = nil
      if reply then return reply, id end
    end
    if conn.exit then
      local why = conn.stderr:gsub("%s+$", "")
      fail("the server stopped with exit code " .. tostring(conn.exit) .. (why ~= "" and ": " .. why or ""))
    end
    if in_turn and den.cancelled() then return nil end
    if den.now() > deadline then return nil end
    den.sleep(pause)
    pause = math.min(pause * 2, 32)
  end
end

---------------------------------------------------------------- HTTP
local BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(text)
  local out = {}
  for i = 1, #text, 3 do
    local a, b, c = text:byte(i, i + 2)
    local n = a << 16 | (b or 0) << 8 | (c or 0)
    for shift = 18, 0, -6 do
      local missing = shift == 0 and not c or shift == 6 and not b
      local at = (n >> shift & 63) + 1
      out[#out + 1] = missing and "=" or BASE64:sub(at, at)
    end
  end
  return table.concat(out)
end

-- A header value as the protocol wants it: base64 when it is not plain ASCII.
local function header_value(value)
  local text = tostring(value)
  if text:match("[^\32-\126]") or text:match("^%s") or text:match("%s$") or text:match("^=%?base64%?.*%?=$") then
    return "=?base64?" .. base64(text) .. "?="
  end
  return text
end

-- Reads an SSE stream up to the answer to `id`.
local function read_events(s, response, id)
  local read = sse.reader()
  while true do
    local chunk = response:read()
    if not chunk then return nil end
    for _, data in ipairs(read(chunk)) do
      local ok, message = pcall(json.decode, data)
      if ok and type(message) == "table" then
        if message.method == nil and message.id == id then return message end
        on_message(s, message)
      end
    end
  end
end

-- Posts one message; returns the HTTP status, the answer (nil without one) and the headers.
local function post(s, message, timeout, extra)
  local headers = { ["content-type"] = "application/json", accept = "application/json, text/event-stream" }
  for name, value in pairs(s.headers) do headers[name] = value end
  local modern = type(message.params) == "table" and message.params._meta ~= nil
  local version = modern and MODERN or s.version
  if version then headers["mcp-protocol-version"] = version end
  if s.session then headers["mcp-session-id"] = s.session end
  if modern then
    headers["mcp-method"] = message.method
    if message.params.name then headers["mcp-name"] = header_value(message.params.name) end
  end
  for name, value in pairs(extra or {}) do headers[name] = value end
  local response = den.http.open({ method = "POST", url = s.config.url, headers = headers,
    body = json.encode(message), timeout = timeout })
  local reply
  if (response.headers["content-type"] or ""):match("^text/event%-stream") then
    reply = read_events(s, response, message.id)
  else
    local parts = {}
    for chunk in function() return response:read() end do parts[#parts + 1] = chunk end
    local ok, decoded = pcall(json.decode, table.concat(parts))
    if ok and type(decoded) == "table" then reply = decoded end
  end
  response:close()
  return response.status, reply, response.headers
end

---------------------------------------------------------------- both transports
function send(s, message)
  if s.config.url then return post(s, message, 30000) end
  s.conn.proc:write(json.encode(message) .. "\n")
end

-- Sends a request and returns the answer: {result} or {error = {message}}.
local function ask(s, message, timeout, in_turn, headers)
  if s.config.url then
    local status, reply = post(s, message, timeout, headers)
    if status == 404 and s.session then return nil, "session" end
    if not reply or not (reply.result or reply.error) then fail("the server answered HTTP " .. status .. " without a result") end
    return reply
  end
  send(s, message)
  local reply = wait(s, { message.id }, timeout, in_turn)
  if reply then return reply end
  pcall(send, s, { jsonrpc = "2.0", method = "notifications/cancelled", params = { requestId = message.id } })
  fail(in_turn and den.cancelled() and "cancelled" or "no answer after " .. timeout // 1000 .. " s")
end

-- "modern" or "legacy", from the answer to the probe.
local function era_of(reply)
  local versions
  if reply and type(reply.result) == "table" then versions = reply.result.supportedVersions end
  local err = reply and reply.error
  if type(err) == "table" then
    if err.code == -32022 and type(err.data) == "table" then versions = err.data.supported end
    if err.code == -32020 or err.code == -32021 then fail(tostring(err.message)) end
  end
  if type(versions) ~= "table" then return "legacy" end
  local old
  for _, version in ipairs(versions) do
    if version == MODERN then return "modern" end
    old = old or legacy_versions[version]
  end
  return old and "legacy" or fail("no common protocol version; the server has " .. table.concat(versions, ", "))
end

local function initialize_request(s)
  return request_of(s, "initialize",
    { protocolVersion = LEGACY, capabilities = {}, clientInfo = { name = "den", version = "1" } })
end

local function initialized(s, reply)
  if not reply then fail("no answer to initialize") end
  if reply.error then fail("initialize failed: " .. tostring(reply.error.message)) end
  local version = type(reply.result) == "table" and reply.result.protocolVersion
  if not legacy_versions[version] then fail("unknown protocol version " .. tostring(version)) end
  s.era, s.version = "legacy", version
  send(s, { jsonrpc = "2.0", method = "notifications/initialized" })
end

local function connect_stdio(s)
  open_stdio(s)
  local probe = request_of(s, "server/discover", nil, true)
  local alive, reply = pcall(function()
    send(s, probe)
    return (wait(s, { probe.id }, PROBE_TIMEOUT))
  end)
  if alive and reply and era_of(reply) == "modern" then
    s.era = "modern"
    return
  end
  -- Some legacy servers exit on a first message that is not `initialize`.
  if not alive then open_stdio(s) end
  local first = initialize_request(s)
  send(s, first)
  -- A slow start can bring the answer to the probe only now.
  local late, id = wait(s, alive and not reply and { probe.id, first.id } or { first.id }, CONNECT_TIMEOUT)
  if late and id == probe.id then
    if era_of(late) == "modern" then
      s.era = "modern"
      return
    end
    late = wait(s, { first.id }, CONNECT_TIMEOUT)
  end
  initialized(s, late)
end

local function connect_http(s)
  s.headers = {}
  for name, value in pairs(s.config.headers or {}) do s.headers[name] = resolve(value) end
  local status, reply = post(s, request_of(s, "server/discover", nil, true), 30000)
  if status == 401 or status == 403 then
    fail("HTTP " .. status .. ": set a token in `headers`; den has no OAuth sign-in")
  end
  if era_of(reply) == "modern" then
    s.era = "modern"
    return
  end
  local headers
  status, reply, headers = post(s, initialize_request(s), 30000)
  if not reply then fail("the server answered initialize with HTTP " .. status) end
  s.session = headers["mcp-session-id"]
  initialized(s, reply)
end

---------------------------------------------------------------- tools
-- The arguments a modern HTTP server wants as headers: {{path, header}, ...}. Fails when the
-- schema marks a value that cannot be one; the protocol then forbids the use of the tool.
local function header_parameters(schema)
  local found, seen = {}, {}
  local function walk(node, path)
    local name = node["x-mcp-header"]
    if name ~= nil then
      local kind = node.type
      if not path or type(name) ~= "string" or not name:match("^[%w!#$%%&'*+.^_`|~-]+$") or seen[name:lower()]
        or not (kind == "string" or kind == "integer" or kind == "boolean") then
        fail("bad x-mcp-header")
      end
      seen[name:lower()] = true
      found[#found + 1] = { path = path, header = "mcp-param-" .. name }
    end
    for key, value in pairs(node) do
      if key == "properties" and path and type(value) == "table" then
        for property, child in pairs(value) do
          if type(child) == "table" then
            local deeper = table.move(path, 1, #path, 1, {})
            deeper[#deeper + 1] = property
            walk(child, deeper)
          end
        end
      elseif type(value) == "table" then
        walk(value, nil)
      end
    end
  end
  walk(schema, {})
  return found
end

local function parameter_headers(tool, input)
  local headers = {}
  for _, parameter in ipairs(tool.parameters) do
    local value = input
    for _, key in ipairs(parameter.path) do
      if type(value) ~= "table" then break end
      value = value[key]
    end
    if value ~= nil and type(value) ~= "table" then headers[parameter.header] = header_value(value) end
  end
  return headers
end

local function result_text(result, for_script)
  local parts = {}
  for _, item in ipairs(type(result.content) == "table" and result.content or {}) do
    if item.type == "text" then
      parts[#parts + 1] = tostring(item.text)
    elseif item.type == "resource_link" then
      parts[#parts + 1] = tostring(item.name) .. ": " .. tostring(item.uri)
    elseif item.type == "resource" and type(item.resource) == "table" and item.resource.text then
      parts[#parts + 1] = item.resource.text
    else
      parts[#parts + 1] = "[" .. tostring(item.type) .. " left out: den shows only text of MCP tools]"
    end
  end
  if #parts == 0 and result.structuredContent ~= nil then parts[1] = json.encode(result.structuredContent) end
  local text = table.concat(parts, "\n")
  if for_script and #text > MAX_SCRIPT_RESULT then
    fail("the result has " .. #text .. " bytes, and a script can get " .. MAX_SCRIPT_RESULT .. ". Ask for less")
  end
  if for_script or #text <= MAX_RESULT then return text end
  local start = cut.head(text, MAX_RESULT)
  return start .. "\n[cut: the first " .. #start .. " of " .. #text .. " bytes]"
end

local connect

local function call(s, tool, input, for_script)
  -- A server that stopped starts again. The call that was running then is lost: it may have had an effect.
  if s.state ~= "on" then connect(s) end
  if s.state ~= "on" then return { content = s.name .. ": " .. tostring(s.problem or s.state), is_error = true } end
  local timeout = (tonumber(s.config.timeout) or 60) * 1000 // 1 | 0
  local ok, reply = pcall(function()
    local function once()
      return ask(s, request_of(s, "tools/call", { name = tool.name, arguments = input or {} }), timeout, true,
        s.era == "modern" and parameter_headers(tool, input) or nil)
    end
    local answer, why = once()
    if why == "session" then
      -- The server forgot the session and did not run the call.
      s.session = nil
      connect_http(s)
      answer = once() or fail("the server refuses the new session")
    end
    return answer
  end)
  if not ok then return { content = s.name .. ": " .. clean(s, reply), is_error = true } end
  if reply.error then return { content = s.name .. ": " .. clean(s, reply.error.message), is_error = true } end
  if reply.result.resultType == "input_required" then
    return { content = s.name .. ": the tool asks the user for input, which den does not support", is_error = true }
  end
  local fits, text = pcall(result_text, reply.result, for_script)
  return { content = fits and text or s.name .. ": " .. clean(s, text), is_error = not fits or reply.result.isError == true }
end

local taken = {}

-- A name every provider accepts, and that no other tool has.
local function tool_name(s, name)
  local full = ("mcp__" .. s.name .. "__" .. name):gsub("[^%w_]", "_")
  if #full <= MAX_NAME and not taken[full] then return full end
  local hash = 5381
  for i = 1, #s.name + #name + 1 do hash = (hash * 33 + (s.name .. "\0" .. name):byte(i)) & 0xffffffff end
  return full:sub(1, MAX_NAME - 9) .. string.format("_%08x", hash)
end

local function forget_tools(s)
  for _, name in ipairs(s.tools) do
    den.remove_tool(name)
    taken[name] = nil
  end
  s.tools, s.skipped = {}, {}
end

function refresh(s)
  local list, cursor = {}, nil
  for _ = 1, 100 do
    local reply = ask(s, request_of(s, "tools/list", { cursor = cursor }), 60000)
    if not reply or reply.error then fail("tools/list failed: " .. tostring(reply and reply.error.message)) end
    for _, tool in ipairs(reply.result.tools or {}) do list[#list + 1] = tool end
    cursor = reply.result.nextCursor
    if cursor == nil then break end
  end
  forget_tools(s)
  for _, tool in ipairs(list) do
    local schema = type(tool.inputSchema) == "table" and tool.inputSchema or { type = "object" }
    local ok, parameters = true, {}
    if s.config.url and s.era == "modern" then ok, parameters = pcall(header_parameters, schema) end
    local name = tool_name(s, tostring(tool.name))
    if ok and not taken[name] then
      local entry = { name = tool.name, parameters = parameters }
      den.tool({ name = name, description = tool.description or tool.title or "", parameters = schema,
        deferred = not s.config.direct and s.name or nil,
        -- A call with a parent comes from a tool, such as one that runs a script.
        run = function(input, this) return call(s, entry, input, this.parent ~= nil) end })
      taken[name] = true
      s.tools[#s.tools + 1] = name
    else
      s.skipped[#s.skipped + 1] = tostring(tool.name)
    end
  end
end

---------------------------------------------------------------- servers
local function config_path() return paths.join(data_dir, "mcp.json") end

local function show()
  local failed, enabled = {}, {}
  for _, name in ipairs(order) do
    if servers[name].enabled then enabled[#enabled + 1] = { name = name, from = config_path() } end
    if servers[name].state == "failed" then failed[#failed + 1] = name end
  end
  local text = config_problem or #failed > 0 and table.concat(failed, ", ") .. " failed; see /mcp" or nil
  den.ui.loaded("mcp", enabled)
  den.ui.status("mcp", text and "● MCP · " .. text, { color = "bad" })
  den.ui.list_changed("mcp")
end

local function disconnect(s)
  local conn = s.conn
  s.conn, s.era, s.version, s.session = nil, nil, nil, nil
  if conn then pcall(conn.proc.kill, conn.proc) end
end

local function check(config)
  if config.type ~= nil and config.type ~= "stdio" and config.type ~= "http" and config.type ~= "streamable-http" then
    fail("type " .. tostring(config.type) .. " is not supported; use stdio or http")
  end
  if (type(config.command) == "string") == (type(config.url) == "string") then fail("it needs a command or a url") end
end

function connect(s)
  while s.state == "connecting" do den.sleep(20) end
  if s.state == "on" or not s.enabled then return end
  s.problem = nil
  set_state(s, "connecting")
  disconnect(s)
  local ok, err = pcall(function()
    check(s.config);
    (s.config.url and connect_http or connect_stdio)(s)
    refresh(s)
  end)
  s.state = ok and "on" or "failed"
  if not ok then s.problem = clean(s, err) end
  -- `/mcp off` can come during the start.
  if not s.enabled then s.state = "off" end
  if s.state ~= "on" then
    disconnect(s)
    forget_tools(s)
  end
  show()
end

---------------------------------------------------------------- config
local function read_config(path)
  local ok, text = pcall(den.fs.read, path)
  if not ok then return nil end
  local decoded, config = pcall(json.decode, text)
  if decoded and type(config) == "table" and type(config.mcpServers or {}) == "table" then return config end
  fail("cannot read " .. path .. ": expected {\"mcpServers\": {...}}")
end

local function load_config()
  local ok, err = pcall(function()
    local own = read_config(config_path()) or {}
    for name, entry in pairs(own.mcpServers or {}) do
      if type(entry) ~= "table" or not name:match("^[%w_-]+$") then fail("bad server entry " .. name) end
      order[#order + 1] = name
      servers[name] = { name = name, config = entry, tools = {}, skipped = {} }
    end
  end)
  if not ok then config_problem = tostring(err) end
  table.sort(order)
  for _, s in pairs(servers) do
    s.enabled = s.config.enabled ~= false
    s.state = s.enabled and "waiting" or "off"
  end
end

-- JSON with one member per line, because people edit the file.
local function pretty(value)
  local out, depth, in_string, text = {}, 0, false, json.encode(value)
  local function newline() out[#out + 1] = "\n" .. ("  "):rep(depth) end
  local i = 1
  while i <= #text do
    local c = text:sub(i, i)
    if in_string then
      if c == "\\" then
        i = i + 1
        c = c .. text:sub(i, i)
      elseif c == '"' then
        in_string = false
      end
      out[#out + 1] = c
    elseif text:match("^[{%[][}%]]", i) then
      out[#out + 1] = text:sub(i, i + 1)
      i = i + 1
    elseif c == "{" or c == "[" then
      depth = depth + 1
      out[#out + 1] = c
      newline()
    elseif c == "}" or c == "]" then
      depth = depth - 1
      newline()
      out[#out + 1] = c
    else
      in_string = c == '"'
      out[#out + 1] = c == ":" and ": " or c
      if c == "," then newline() end
    end
    i = i + 1
  end
  return table.concat(out) .. "\n"
end

local function save_enabled(name, enabled)
  local own = read_config(config_path()) or {}
  own.mcpServers = own.mcpServers or {}
  own.mcpServers[name] = own.mcpServers[name] or {}
  own.mcpServers[name].enabled = enabled
  den.fs.write(config_path(), pretty(own))
end

---------------------------------------------------------------- session
-- The start of the names of the tools of a server.
local function prefix_of(s) return ("mcp__" .. s.name .. "__"):gsub("[^%w_]", "_"):sub(1, MAX_NAME - 9) end

-- Whether --tools lets this den call a tool of the server.
local function is_allowed(s)
  for _, name in ipairs(allowed or { prefix_of(s) }) do
    if name:sub(1, #prefix_of(s)) == prefix_of(s) then return true end
  end
  return false
end

-- A line for each server whose tools are deferred, for the model. Only the config decides it, not the state of a
-- server: a change of the system prompt costs the whole prompt cache.
local function server_lines()
  local lines = {}
  for _, name in ipairs(order) do
    local s = servers[name]
    if s.enabled and not s.config.direct and is_allowed(s) then
      local about = type(s.config.description) == "string" and s.config.description:gsub("%s+", " ") or ""
      lines[#lines + 1] = "- " .. name .. (about ~= "" and ": " .. cut.chars(about, MAX_DESCRIPTION) or "")
    end
  end
  return table.concat(lines, "\n")
end

-- The lines in the system prompt: those of the start of the session.
local prompt_servers = ""

-- The name of the tool through which the model reaches deferred tools, or nil.
local function finder()
  for _, tool in ipairs(den.tools()) do
    if tool.finds_deferred then return tool.name end
  end
end

local function busy(list)
  for _, s in pairs(list) do
    if s.state == "connecting" or s.state == "waiting" then return true end
  end
  return false
end

-- Waits until each server of `list` started or failed, at most `limit` ms.
local function settle(list, limit)
  local deadline = den.now() + limit
  while busy(list) and den.now() < deadline and not den.cancelled() do den.sleep(20) end
end

-- /new and /resume fire session_start again; the servers stay.
den.on("session_start", function(event)
  if data_dir then
    if not event.resumed then prompt_servers = server_lines() end
    return
  end
  data_dir, interactive, allowed = event.data_dir, event.interactive, event.tools
  load_config()
  prompt_servers = server_lines()
  show()
  for _, name in ipairs(order) do
    if servers[name].enabled then den.task(function() connect(servers[name]) end) end
  end
end)

-- The request has the tools of these servers, so it waits for them.
den.on("before_turn", function()
  local found = finder()
  local in_request = {}
  for _, s in pairs(servers) do
    if s.config.direct or not found then in_request[#in_request + 1] = s end
  end
  settle(in_request, TURN_WAIT)
end)

den.on("before_turn", function()
  local name = prompt_servers ~= "" and finder()
  if not name then return end
  return "# MCP servers\nThe tools of these servers are not in your list of tools. Use `" .. name
    .. "` to look them up and to call them.\n" .. prompt_servers
end, { preview = true })

-- Tells the model of `/mcp on` and `/mcp off` after its prompt, because the system prompt stays as it is.
den.on("before_turn", function(event)
  local now = server_lines()
  local last = event.sent[#event.sent]
  if not last and now == prompt_servers then return end
  local name = finder()
  if not name then return end
  local text = now == "" and "There are no MCP servers any more."
    or "The MCP servers changed. `" .. name .. "` now has the tools of these:\n" .. now
  if text ~= last then return { message = text } end
end)

-- Why the tools of a server are not there, or nil.
local function why_missing(s)
  if not s.enabled then return s.name .. " is turned off; the user can turn it on with /mcp" end
  if s.state == "failed" then return s.name .. " did not start: " .. tostring(s.problem) end
  if busy({ s }) then return s.name .. " still starts; try again later" end
end

-- A call for a tool that is not there yet waits for its server. This handler runs before den looks for the tool.
den.on("tool_call", function(event)
  local named = {}
  for _, name in ipairs(order) do
    local s = servers[name]
    local is_named = event.name:sub(1, #prefix_of(s)) == prefix_of(s)
    if is_named and is_allowed(s) then named[#named + 1] = s end
  end
  if #named == 0 or taken[event.name] then return end
  settle(named, CALL_WAIT)
  if taken[event.name] then return end
  for _, s in ipairs(named) do
    local why = why_missing(s)
    if why then return { block = why } end
  end
end)

den.on("deferred_tools", function(event)
  local asked = {}
  for _, name in ipairs(order) do
    local s = servers[name]
    local is_asked = event.group == name or event.group == nil and s.enabled and not s.config.direct
    if is_asked and is_allowed(s) then asked[#asked + 1] = s end
  end
  settle(asked, event.group and CALL_WAIT or TURN_WAIT)
  local notes = {}
  for _, s in ipairs(asked) do
    notes[#notes + 1] = why_missing(s)
      or s.config.direct and "the tools of " .. s.name .. " are in your list of tools: call them from there" or nil
  end
  return #notes > 0 and table.concat(notes, "\n") or nil
end)

-- The protocol ends a stdio server by closing its input, and an HTTP session with DELETE. The core
-- kills what is left.
den.on("shutdown", function()
  local open = 0
  for _, s in pairs(servers) do
    local conn = s.conn
    if conn and not conn.exit then
      open = open + 1
      den.task(function()
        pcall(conn.proc.close_stdin, conn.proc)
        while not conn.exit do den.sleep(10) end
        open = open - 1
      end)
    elseif s.session then
      open = open + 1
      den.task(function()
        local headers = { ["mcp-session-id"] = s.session, ["mcp-protocol-version"] = s.version }
        for name, value in pairs(s.headers) do headers[name] = value end
        pcall(den.http, { method = "DELETE", url = s.config.url, headers = headers, timeout = EXIT_WAIT })
        open = open - 1
      end)
    end
  end
  local deadline = den.now() + EXIT_WAIT
  while open > 0 and den.now() < deadline do den.sleep(10) end
end)

local function state_of(s)
  return s.state .. (s.state == "on" and ", " .. #s.tools .. " tools" or "")
end

local function describe(s)
  local line = s.name .. ": " .. state_of(s)
  if s.problem then line = line .. "\n  " .. s.problem:gsub("\n", "\n  ") end
  if #s.skipped > 0 then line = line .. "\n  left out: " .. table.concat(s.skipped, ", ") end
  return line
end

local function stop(s)
  s.state, s.problem = "off", nil
  disconnect(s)
  forget_tools(s)
end

local function start(s)
  connect(s)
  show()
  return describe(s)
end

local function turn_on(name)
  local s = servers[name]
  save_enabled(name, true)
  s.enabled = true
  return start(s)
end

local function turn_off(name)
  local s = servers[name]
  save_enabled(name, false)
  s.enabled = false
  -- During a start, `connect` sees that the server is off.
  if s.state ~= "connecting" then stop(s) end
  return start(s)
end

local function restart(name)
  local s = servers[name]
  if s.state ~= "connecting" then stop(s) end
  return start(s)
end

local marks = { on = { "●", "good" }, failed = { "✗", "bad" }, off = { "○", "dim" }, stopped = { "○", "warning" } }
local starting = { "◌", "warning" }

local function row_of(s)
  -- A server that the user turned off can still be in its start.
  local mark = s.enabled and (marks[s.state] or starting) or marks.off
  local label = s.name
  if s.problem then label = label .. ": " .. s.problem end
  if #s.skipped > 0 then label = label .. " · left out: " .. table.concat(s.skipped, ", ") end
  return { id = s.name, mark = mark[1], color = mark[2], label = label,
    values = { { text = s.enabled and state_of(s) or "off", color = s.problem and "bad" or "dim" } } }
end

-- The whole problem of a server that did not start, for a page.
local function problem_of(name)
  local s = servers[name]
  return s.problem and describe(s) or nil
end

local actions = {
  { key = "enter", label = "on or off", run = function(name)
    local turn = servers[name].enabled and turn_off or turn_on
    turn(name)
    return problem_of(name)
  end },
  { key = "ctrl+r", label = "restart", run = function(name)
    if not servers[name].enabled then fail(name .. " is off; enter turns it on") end
    restart(name)
    return problem_of(name)
  end },
}

local function list()
  if config_problem then fail(config_problem) end
  -- In the TUI, the list shows each change of a state. `den -p` prints it once.
  if not interactive then settle(servers, TURN_WAIT) end
  local rows = {}
  for i, name in ipairs(order) do rows[i] = row_of(servers[name]) end
  return { title = "MCP servers", empty = "No MCP servers. Add them to " .. config_path(), rows = rows, actions = actions }
end

local function server_choices()
  if config_problem then fail(config_problem) end
  local choices = {}
  for i, name in ipairs(order) do choices[i] = { value = name, description = state_of(servers[name]) } end
  return choices
end

local server = { name = "server", description = "A server of mcp.json", required = true, choices = server_choices }

den.command("mcp", list, { description = "MCP servers and their tools", subcommands = {
  { name = "on", description = "Turn a server on", run = turn_on, argument = server },
  { name = "off", description = "Turn a server off", run = turn_off, argument = server },
  { name = "restart", description = "Start a server again", run = restart, argument = server },
} })
