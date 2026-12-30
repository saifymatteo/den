-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- cli: finds, checks and starts the `claude` executable. It owns the result of the last good login check.
local cut = require("den.text")
local home = require("den.paths").home
local json = den.json
local cli = {}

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

cli.install_hint = "Claude Code is not installed. Install it with `npm install -g @anthropic-ai/claude-code` "
  .. "or set DEN_CLAUDE_BIN to the executable."
local LOGIN_HINT = "Claude Code is installed but not logged in. Run `claude auth login`, or put "
  .. "the token from `claude setup-token` into /settings."

--- The environment of every `claude` child (src/claude-cli.ts:147-165).
function cli.environment()
  local env = {}
  for k, v in pairs(child_env) do env[k] = v end
  local dir = den.env("DEN_CLAUDE_CONFIG_DIR")
  if dir and dir ~= "" then env.CLAUDE_CONFIG_DIR = dir end
  local token = den.setting("token")
  if token ~= "" then env.CLAUDE_CODE_OAUTH_TOKEN = token end
  return env
end

--- The full path of `claude`, or nil.
function cli.path() return den.proc.which(den.env("DEN_CLAUDE_BIN") or "claude") end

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

--- The program and the arguments for den.proc.spawn. Windows (src/claude-cli.ts:415-480): spawn starts a program
--- directly, so a .cmd/.bat shim goes through cmd.exe and a .ps1 through PowerShell.
function cli.launch(path, args)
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

--- The end of some output of `claude`, for an error text, which also goes to the event log. Lines that can name
--- the account (its email or organization) are left out.
function cli.tail(output)
  local lines = {}
  for line in output:gmatch("[^\r\n]+") do
    if not line:find("@", 1, true) and not line:lower():find("organization", 1, true) then lines[#lines + 1] = line end
  end
  local text = table.concat(lines, "\n"):gsub("^%s+", ""):gsub("%s+$", "")
  if #text <= 500 then return text end
  return "..." .. cut.tail(text, 500)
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
  local cmd, argv = cli.launch(path, { "auth", "status" })
  local ok, proc = pcall(den.proc.spawn, { cmd = cmd, args = argv, env = env, timeout = 30000 })
  if not ok then return { message = "Claude Code status check failed: " .. tostring(proc) } end
  local stdout, stderr, event = proc:collect()
  local payload = status_payload(stdout)
  if not payload then
    -- A launch or CLI failure must not pass for a logout.
    local output = cli.tail(stdout)
    if output == "" then output = cli.tail(stderr) end
    if output == "" then output = "(no output to show)" end
    return { message = "Claude Code status check failed (exit " .. tostring(event.exit)
      .. "): unexpected auth status output: " .. output }
  end
  if payload.loggedIn ~= true then return { message = LOGIN_HINT } end
  local plan = type(payload.subscriptionType) == "string" and payload.subscriptionType or nil
  return { logged_in = true, plan = plan }
end

local ready_cache = {} -- by path and environment: until when the check counts

--- Raises when `claude` is not logged in. A good check is kept for 60 s (claude-cli.ts:271-304).
function cli.check_login(path, env)
  local key = table.concat({ path, den.env("PATH") or "", home() or "", env.CLAUDE_CONFIG_DIR or "" }, "\0")
  local hit = ready_cache[key]
  if hit and hit > den.now() then return end
  local status = auth_status(path, env)
  if not status.logged_in then
    ready_cache[key] = nil
    error("claude-code: " .. status.message, 0)
  end
  ready_cache[key] = den.now() + 60000
end

--- The answer of /claude-code-status.
function cli.status()
  local path = cli.path()
  if not path then return cli.install_hint end
  local status = auth_status(path, cli.environment())
  if not status.logged_in then return status.message end
  return "Claude Code is installed and logged in" .. (status.plan and (" (" .. status.plan .. ")") or "")
end

-- Asks Claude Code for the selectable models: a control `initialize` on a probe process (claude-cli.ts:317-413).
local function discover_models(path, env)
  -- With these flags Claude Code lists fewer models, and names them without the version.
  -- json.null also removes a flag that den inherits.
  env.DISABLE_TELEMETRY, env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = json.null, json.null
  local args = { "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--model",
    "default", "--tools", "", "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
    "--permission-mode", "dontAsk", "--permission-prompts", "none", "--no-session-persistence",
    "--mcp-config", '{"mcpServers":{}}' }
  local cmd, argv = cli.launch(path, args)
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
        error("Claude Code model discovery failed" .. (#stderr > 0 and ": " .. cli.tail(table.concat(stderr, "\n")) or ""), 0)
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

--- The model list of the provider (`/model`): the selectable models of Claude Code, by the full id that
--- an alias such as `opus` stands for. `default` is left out: it is one of the others.
function cli.models()
  local path = cli.path()
  if not path then error(cli.install_hint, 0) end
  local list, seen = {}, {}
  for _, m in ipairs(discover_models(path, cli.environment())) do
    local id = m.resolvedModel or m.value
    if m.value ~= "default" and not seen[id] then
      seen[id] = true
      list[#list + 1] = { id = id, name = m.displayName, context_window = model_window(m) }
    end
  end
  return list
end

return cli
