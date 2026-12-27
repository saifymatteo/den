-- herdr-gui: keeps the session of den on its Herdr GUI terminal, in the label `settings.pi-resume`.
-- Matteo's shell profile (Settings, herdr/agent-resume.py) reads the label after a reboot or a
-- crash and reopens the session. Pi and Claude Code use the same label; its name predates den.
--
-- den also sends the terminal a resume command (OSC 7577), but a shell profile that replaces the
-- shell, as Lig does, loses it.
--
--   session_start, before_turn  write the record when it changed
--   shutdown                    remove it after a quit; a signal or /reload keeps it
--
-- Only in the TUI, in a kept terminal that sits in a tab of the GUI. Failures are ignored.

local LABEL = "settings.pi-resume"
local TIMEOUT = 3000

local terminal, socket, scope = den.env("HC_TERMINAL_ID"), den.env("HC_TERMINAL_SOCKET"), den.env("HC_SCOPE")
if not (terminal and socket and scope) or den.platform() == "windows" then return end
-- Inside tmux, or started by pi's shell tool, the terminal belongs to another program.
if den.env("TMUX") or den.env("PI_SESSION_ID") then return end

local bin = den.env("DEN_HERDR_CORE_BIN") or "herdr-core"
local record -- what this session should have in the label
local written -- what den last wrote

-- Runs herdr-core with `args`; returns its JSON answer, or nil on any failure.
local function core(args)
  args[#args + 1] = "--json"
  local ok, answer = pcall(function()
    local proc = den.proc.spawn({ cmd = bin, args = args, env = { HC_SOCKET = socket }, timeout = TIMEOUT })
    local out, _, exit = proc:collect()
    return exit.exit == 0 and den.json.decode(out) or nil
  end)
  return ok and answer or nil
end

local function labels()
  local t = core({ "get", terminal })
  return t and t.keep and t.labels or {}
end

local function remember()
  if not record or record == written then return end
  local current = labels()
  if not (current["herdr.space"] and current["herdr.tab"]) then return end
  if core({ "label", terminal, LABEL .. "=" .. record }) then written = record end
end

den.on("session_start", function(event)
  if not event.interactive then return end
  record = den.json.encode({
    version = 1,
    agent = "den",
    scope = scope,
    session = event.session_id,
    file = event.data_dir .. "/sessions/" .. event.session_id .. ".jsonl",
    cwd = den.cwd(),
    -- Set when agent-resume.py started den: it then knows the record as its own.
    owner = den.env("SETTINGS_PI_RESUME_OWNER") or "den",
  })
  remember()
end)

den.on("before_turn", function() remember() end)

den.on("shutdown", function(event)
  if event.reason ~= "quit" or not written then return end
  if labels()[LABEL] == written then core({ "label", terminal, LABEL .. "=" }) end
end)
