-- Bundled `hindsight` extension: memory over the Hindsight HTTP API.
-- Reads ~/.hindsight/coding-agent.json (or $HINDSIGHT_CONFIG), the config of
-- the Hindsight coding-agent client, so den uses the same server, token and bank.
-- - before_turn: recall memories for the prompt and add them to the system prompt.
-- - stop: retain the session as one document (document_id = session id).
-- - tool `reflect`: a deep question to the bank.
-- - session_start in daemon mode: start the local daemon when /health fails.
-- Memory never blocks a turn: a failure shows in the status item "hindsight".

local DAEMON_PORT = 9077
local CLOUD_URL = "https://api.hindsight.vectorize.io"
local DEFAULT_PROFILE = "coding-agent"
local HEALTH_TIMEOUT = 2000
local READY_TIMEOUT = 30000
local READY_POLL = 500
local DEFAULT_TEMPLATE = "coding-agent::{gitProject}"
-- The self-hosted server can take over 20 s to recall.
local RECALL_TIMEOUT = 30000
local RETAIN_TIMEOUT = 15000
local REFLECT_TIMEOUT = 330000
local ACTION_TARGET_CAP = 100
local TARGET_KEYS = { "file_path", "path", "notebook_path", "command", "pattern", "query", "url", "name", "id" }

local function status(text) den.ui.status("hindsight", text) end

local function try_read(path)
  local ok, text = pcall(den.fs.read, path)
  if ok then return text end
end

local function home() return den.env("HOME") or den.env("USERPROFILE") end

local function read_config()
  local path = den.env("HINDSIGHT_CONFIG")
  if not path then
    local dir = home()
    if not dir then return nil end
    path = dir .. "/.hindsight/coding-agent.json"
  end
  local text = try_read(path)
  if not text then return nil end
  local ok, config = pcall(den.json.decode, text)
  if not ok or type(config) ~= "table" then
    status("bad config " .. path)
    return nil
  end
  if config.disabled then return nil end
  return config
end

-- Host functions are not served while an extension loads, so the config is
-- read at session_start. Without a config every handler does nothing.
local config

---------------------------------------------------------------- server and bank
local function api_url()
  if config.serverMode == "daemon" then return "http://127.0.0.1:" .. (config.apiPort or DAEMON_PORT) end
  return ((config.apiUrl or CLOUD_URL):gsub("/+$", ""))
end

local function headers()
  local h = {}
  if type(config.apiHeaders) == "table" then
    for k, v in pairs(config.apiHeaders) do
      if type(v) == "string" then h[k] = v end
    end
  end
  if config.apiToken and config.apiToken ~= "" then h.Authorization = "Bearer " .. config.apiToken end
  return h
end

local function parent(dir) return dir:match("^(.+)[/\\][^/\\]+$") end
local function basename(dir) return dir:match("([^/\\]+)[/\\]*$") or dir end

--- Name of the git project of `dir`: the main worktree for a linked worktree,
--- else the directory that holds `.git`, else `dir` itself.
local function git_project(dir)
  local at = dir:gsub("[/\\]+$", "")
  while at and at ~= "" do
    local link = try_read(at .. "/.git")
    if link then
      local gitdir = link:match("^gitdir:%s*(.-)%s*$")
      local main = gitdir and gitdir:match("^(.*)[/\\]%.git[/\\]worktrees[/\\]")
      return basename(main or at)
    end
    if try_read(at .. "/.git/HEAD") then return basename(at) end
    at = parent(at)
  end
  return basename(dir)
end

-- Host functions yield, and Lua cannot yield inside a gsub callback,
-- so the values are read before the substitution.
local function expand(template, cwd)
  local values = {
    gitProject = git_project(cwd),
    project = basename(cwd),
    harness = "den",
    channel = den.env("HINDSIGHT_CHANNEL_ID") or "default",
    user = den.env("HINDSIGHT_USER_ID") or "anonymous",
  }
  return (template:gsub("{(%w+)}", values))
end

local function bank_id(cwd)
  local dynamic = config.dynamicBankId
  if dynamic == nil then dynamic = not config.bankId end
  if not dynamic then return config.bankId or "coding" end
  return expand(config.bankIdTemplate or DEFAULT_TEMPLATE, cwd)
end

local function encode(s)
  return (s:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

local session = {}

--- POSTs `body` to the bank path `suffix`. Returns the decoded JSON reply,
--- or nil and a short reason.
local function post(suffix, body, timeout)
  local url = api_url() .. "/v1/default/banks/" .. encode(session.bank) .. suffix
  local ok, res = pcall(den.http, { method = "POST", url = url, headers = headers(), body = body, timeout = timeout })
  if not ok then return nil, (tostring(res):gsub("^.-den%.http: ", "")) end
  if res.status < 200 or res.status >= 300 then return nil, "HTTP " .. res.status .. " " .. res.body:sub(1, 200) end
  local decoded, reply = pcall(den.json.decode, res.body)
  if not decoded then return {} end
  return reply or {}
end

---------------------------------------------------------------- daemon
local function healthy(timeout)
  local ok, res = pcall(den.http, { url = api_url() .. "/health", timeout = timeout or HEALTH_TIMEOUT })
  return ok and res.status >= 200 and res.status < 300
end

--- Starts the daemon with `uvx hindsight-embed@<version> daemon --profile <profile> start`,
--- then polls /health for at most READY_TIMEOUT. Returns nil, or a short reason.
local function start_daemon()
  local args = { "hindsight-embed@" .. (config.embedVersion or "latest"), "daemon", "--profile",
    config.daemonProfile or DEFAULT_PROFILE, "start" }
  local ok, proc = pcall(den.proc.spawn, { cmd = "uvx", args = args, env = { PATH = den.env("PATH") }, timeout = READY_TIMEOUT })
  if not ok then return "cannot run uvx (install uv: https://docs.astral.sh/uv/)" end
  local _, err, exit = proc:collect()
  if exit.exit ~= 0 then return "daemon start failed: " .. err:sub(1, 200) end
  -- Each poll takes at most 2 * READY_POLL, so the wait stays within READY_TIMEOUT.
  for _ = 1, READY_TIMEOUT // (2 * READY_POLL) do
    if healthy(READY_POLL) then return nil end
    den.sleep(READY_POLL)
  end
  return "daemon not ready after " .. READY_TIMEOUT // 1000 .. " s"
end

den.on("session_start", function(event)
  config = read_config()
  if not config then return end
  if config.serverMode == "daemon" and not healthy() then
    local err = start_daemon()
    if err then
      status(err)
      config = nil
      return
    end
  end
  session.id = event.session_id
  session.bank = bank_id(event.cwd)
end)

---------------------------------------------------------------- recall
den.on("before_turn", function(event)
  if not config then return nil end
  local body = { types = { "observation" }, budget = "low", max_tokens = 2000, include = { entities = den.json.null } }
  if type(config.recallOptions) == "table" then
    for k, v in pairs(config.recallOptions) do body[k] = v end
  end
  body.query = event.prompt
  local reply, err = post("/memories/recall", body, config.injectTimeoutMs or RECALL_TIMEOUT)
  if not reply then
    status("recall failed: " .. err)
    return nil
  end
  local lines = {}
  for _, result in ipairs(reply.results or {}) do
    local text = (result.text or ""):match("^%s*(.-)%s*$")
    if text ~= "" then
      if result.proof_count then text = text .. " (sources: " .. result.proof_count .. ")" end
      lines[#lines + 1] = "- " .. text
    end
  end
  status(#lines .. " memories")
  if #lines == 0 then return nil end
  return "Memories from Hindsight (bank " .. session.bank .. "). Past records: check them against the code.\n"
    .. table.concat(lines, "\n")
end)

---------------------------------------------------------------- retain
-- The session transcript: prompts, tool actions and answers. Each stop
-- retains all of it under the same document_id, so the server replaces the
-- earlier version of the document.
local transcript = {}

local function action_target(input)
  if type(input) ~= "table" then return "" end
  for _, key in ipairs(TARGET_KEYS) do
    local value = input[key]
    if type(value) == "string" and value ~= "" then return " " .. value:sub(1, ACTION_TARGET_CAP) end
  end
  return ""
end

-- A resumed session retains under the same document_id, so the transcript
-- starts from the earlier turns or the server would drop them.
den.on("session_start", function(event)
  if not event.resumed then return end
  for _, message in ipairs(event.history or {}) do
    for _, block in ipairs(message.content or {}) do
      if block.type == "text" then
        local who = message.role == "assistant" and "Assistant: " or "User: "
        transcript[#transcript + 1] = who .. block.text
      elseif block.type == "tool_call" then
        transcript[#transcript + 1] = "Tool: " .. block.name .. action_target(block.input)
      end
    end
  end
end)

den.on("before_turn", function(event)
  transcript[#transcript + 1] = "User: " .. event.prompt
end)

den.on("tool_call", function(call)
  transcript[#transcript + 1] = "Tool: " .. call.name .. action_target(call.input)
end)

den.on("stop", function(event)
  if not config then return end
  if event.text and event.text ~= "" then transcript[#transcript + 1] = "Assistant: " .. event.text end
  local item = {
    content = table.concat(transcript, "\n\n"),
    context = "den coding session",
    document_id = session.id,
    tags = { "harness:den" },
  }
  local reply, err = post("/memories", { items = { item }, async = true }, config.retainTimeoutMs or RETAIN_TIMEOUT)
  if not reply then status("retain failed: " .. err) end
end)

---------------------------------------------------------------- reflect
den.tool({
  name = "reflect",
  description = "Ask the Hindsight memory of this project a deep question: past decisions, their reasons and exact values. "
    .. "Slow (up to minutes). The answer is a past record: check it against the code.",
  parameters = {
    type = "object",
    properties = { query = { type = "string", description = "The question" } },
    required = { "query" },
  },
  run = function(input)
    if not config then return { content = "Hindsight is not configured (~/.hindsight/coding-agent.json).", is_error = true } end
    local body = { query = input.query, budget = config.reflectBudget or "high" }
    local reply, err = post("/reflect", body, config.reflectToolTimeoutMs or REFLECT_TIMEOUT)
    if not reply then
      status("reflect failed: " .. err)
      return { content = "reflect failed: " .. err, is_error = true }
    end
    return ((reply.text or ""):match("^%s*(.-)%s*$"))
  end,
})
