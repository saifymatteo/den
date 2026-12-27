-- herdr: reports den to herdr (https://herdr.dev), the terminal workspace manager for coding agents,
-- as herdr's "add herdr support to your agent" guide describes. herdr then shows den's state in its
-- sidebar, notifies when a turn ends, and reopens the session in the same pane after a restart.
--
-- Only inside a herdr pane (HERDR_ENV=1 with HERDR_PANE_ID and HERDR_BIN_PATH set), and only in
-- the TUI: `den -p` in a pane belongs to whatever runs it. Outside, it does nothing.
--
--   session_start  idle, with the session id and the resume command `den [--data-dir <dir>] -r <id>`
--   before_turn    working
--   stop           idle (after a failed turn too)
--   shutdown       release the pane, waited for
--
-- Reports run in the background and their failures are ignored: herdr never slows den down.

local TIMEOUT = 5000

local pane = den.env("HERDR_PANE_ID")
local bin = den.env("HERDR_BIN_PATH")
local inside = den.env("HERDR_ENV") == "1" and pane and pane ~= "" and bin and bin ~= ""
if not inside then return end

local active = false

-- Each report needs a higher seq than the last, across restarts too: a millisecond timestamp,
-- bumped when two reports fall in the same millisecond.
local last_seq = 0
local function seq()
  last_seq = math.max(last_seq + 1, den.now())
  return tostring(last_seq)
end

-- Runs herdr with `args`; returns the process, or nil when it cannot start.
local function run(args)
  local ok, proc = pcall(den.proc.spawn, { cmd = bin, args = args, timeout = TIMEOUT })
  return ok and proc or nil
end

-- The command that reopens session `id`: `den -r <id>`, with `--data-dir` when den keeps its
-- sessions somewhere other than ~/.den.
local function resume_argv(id, data_dir)
  local argv = { "den" }
  local home = den.env("HOME") or den.env("USERPROFILE")
  local sep = den.platform() == "windows" and "\\" or "/"
  if data_dir and (not home or data_dir ~= home .. sep .. ".den") then
    argv[#argv + 1], argv[#argv + 2] = "--data-dir", data_dir
  end
  argv[#argv + 1], argv[#argv + 2] = "-r", id
  return argv
end

local function report(state, session)
  local args = { "pane", "report-agent", pane, "--source", "den", "--agent", "den", "--state", state, "--seq", seq() }
  if session then
    for _, a in ipairs({ "--agent-session-id", session.session_id, "--" }) do args[#args + 1] = a end
    for _, a in ipairs(resume_argv(session.session_id, session.data_dir)) do args[#args + 1] = a end
  end
  run(args)
end

den.on("session_start", function(event)
  active = event.interactive == true
  if active then report("idle", event) end
end)

den.on("before_turn", function()
  if active then report("working") end
end)

den.on("stop", function()
  if active then report("idle") end
end)

den.on("shutdown", function()
  if not active then return end
  local proc = run({ "pane", "release-agent", pane, "--source", "den", "--agent", "den", "--seq", seq() })
  if proc then pcall(proc.wait, proc) end
end)
