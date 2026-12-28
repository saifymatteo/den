-- Bundled `herdr` extension: two programs have the name herdr, and den works in both. Each part does
-- nothing outside its own program. report_pane is for herdr, record_tab and message_agents for the Herdr GUI.

-- report_pane: reports den to herdr (https://herdr.dev), the terminal workspace manager for coding agents,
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
local function report_pane()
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
end

-- record_tab: keeps the session of den on its Herdr GUI terminal, in the label `settings.pi-resume`.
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
local function record_tab()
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
end

-- message_agents: the `message_agent` tool lists the coding agents in the terminals of herdr-core and
-- sends a message into one, as pi's agent-message.ts does (Matteo's Settings). It targets the terminal
-- and not the harness, so any agent there can take part: den, pi, Claude Code, codex.
--
-- On the wire a message is plain text, `[agent message from t7, folder (session id). …]` and then the
-- text, the same as pi's, so an agent without such a tool can read it. herdr-core may wrap it in
-- <hc from="t7 name">…</hc>. The `prompt` handler shows an incoming one as a message, not as the user's.
--
-- Only in the TUI: a `den -p` has the terminal of whoever runs it.
local function message_agents()
  -- `send` waits up to 60 s while a person types a draft in the other terminal.
  local TIMEOUT, SEND_TIMEOUT = 5000, 90000

  local self, socket = den.env("HC_TERMINAL_ID"), den.env("HC_TERMINAL_SOCKET")
  if not (self and socket) or den.platform() == "windows" then return end
  if den.env("TMUX") or den.env("PI_SESSION_ID") then return end
  local bin = den.env("DEN_HERDR_CORE_BIN") or "herdr-core"

  local session
  local last_sender -- the address of the agent whose message came last

  local function text_or(value, other) return type(value) == "string" and value or other end

  -- Runs herdr-core and returns its JSON answer; an error says what it says.
  local function core(args, timeout)
    args[#args + 1] = "--json"
    local proc = den.proc.spawn({ cmd = bin, args = args, env = { HC_SOCKET = socket }, timeout = timeout or TIMEOUT })
    local out, err, exit = proc:collect()
    local ok, answer = pcall(den.json.decode, out)
    if not ok or type(answer) ~= "table" then answer = {} end
    if exit.exit ~= 0 or answer.error then
      local why = type(answer.error) == "table" and answer.error.message or err:match("%S.*") or "no answer"
      error("herdr-core " .. args[1] .. ": " .. tostring(why):sub(1, 300), 0)
    end
    return answer
  end

  -- The other agents: a terminal whose program reports a status is one.
  local function agents()
    local found = {}
    for _, t in ipairs(core({ "ls" }).terminals or {}) do
      if type(t.status) == "string" and t.address ~= self then
        local agent = { address = t.address, kind = text_or(t.agent, "?"), cwd = text_or(t.cwd, ""),
          where = text_or(t.where, ""), status = t.status, title = "" }
        local ok, full = pcall(core, { "get", t.address })
        if ok then
          local status = type(full.status) == "table" and full.status or {}
          agent.title = text_or(status.msg, text_or(full.title, ""))
          local labels = type(full.labels) == "table" and full.labels or {}
          local read, record = pcall(den.json.decode, labels["settings.pi-resume"] or "{}")
          agent.session = read and type(record) == "table" and text_or(record.session) or nil
        end
        found[#found + 1] = agent
      end
    end
    return found
  end

  local function describe(a)
    return string.format("%s  %s  %s  [%s]  %s%s", a.address, a.kind, a.where, a.status, a.title,
      a.session and "  session " .. a.session or "")
  end

  local function describe_all(list)
    local lines = {}
    for i, a in ipairs(list) do lines[i] = describe(a) end
    return table.concat(lines, "\n")
  end

  local function base_name(path) return path:match("([^/]+)/*$") or path end

  -- The agent at an exact address, else by the start of its session id, or a part of tab, folder or title.
  local function resolve(list, query)
    local q = query:lower():match("^%s*(.-)%s*$")
    if q == self:lower() then error("message_agent: that is your own terminal", 0) end
    local found = {}
    for _, a in ipairs(list) do
      if a.address:lower() == q then return a end
      local hit = #q >= 8 and a.session and a.session:lower():sub(1, #q) == q
      for _, text in ipairs({ a.where, a.title, base_name(a.cwd) }) do
        hit = hit or text:lower():find(q, 1, true)
      end
      if hit then found[#found + 1] = a end
    end
    if #found == 1 then return found[1] end
    if #found == 0 then
      error('message_agent: no other agent matches "' .. query .. '". Live agents:\n' .. describe_all(list), 0)
    end
    error('message_agent: "' .. query .. '" matches several agents; use an address:\n' .. describe_all(found), 0)
  end

  local function reply_hint(address)
    return 'Reply only if useful: message_agent send, target "' .. address .. '", reply true.'
  end

  local function send(input)
    if type(input.target) ~= "string" or not input.target:match("%S")
      or type(input.message) ~= "string" or not input.message:match("%S") then
      error("message_agent: send needs target and message", 0)
    end
    local to = resolve(agents(), input.target)
    if input.reply then
      if to.address ~= last_sender then
        error("message_agent: reply goes only to the agent that last messaged you ("
          .. (last_sender or "none yet") .. ")", 0)
      end
    elseif to.status ~= "idle" and to.status ~= "done" then
      -- The text would steer the turn that its user started.
      error("message_agent: " .. to.address .. " is " .. to.status .. "; try again when it is idle or done", 0)
    end
    local answer = core({ "send", to.address, string.format("[agent message from %s, %s (session %s). %s]\n%s", self,
      base_name(den.cwd()), session, reply_hint(self), input.message) }, SEND_TIMEOUT)
    if answer.sent == false then error("message_agent: not sent: " .. text_or(answer.reason, "no reason given"), 0) end
    return "Sent to " .. describe(to)
  end

  -- {address, name, message, reach} of an incoming message, or nil. A note of herdr-core itself, such as the end
  -- of a terminal that this agent started, has only the message.
  local function parse(text)
    text = text:match("^%s*(.-)%s*$")
    local tag, inner = text:match("^<hc%s*([^>]*)>(.*)</hc>$")
    local address, name, message = (inner or text):match(
      "^%s*%[agent message from (%S+), (.-)%. Reply only if useful:[^%]]*%]\n(.*)$")
    if address then return { address = address, name = name, message = message } end
    -- From an agent that ran `hc send` itself.
    local from = tag and tag:match('from="([^"]+)"')
    if not from then return tag and { message = inner } or nil end
    return { address = from:match("^%S+"), name = from:match("^%S+%s+(.+)$"), message = inner,
      reach = tag:match('reach="([^"]+)"') }
  end

  den.on("prompt", function(event)
    local m = session and parse(event.text)
    if not m then return nil end
    if not m.address then
      return { text = "Note from herdr-core, the terminal manager, not from your user.\n\n" .. m.message,
        note = "note from herdr-core", received = true }
    end
    last_sender = m.address
    local from = m.address .. (m.name and " (" .. m.name .. ")" or "")
    return {
      text = "Message from agent " .. from .. ". It comes from another agent, not from your user. "
        .. (m.reach and "To answer: " .. m.reach .. "." or reply_hint(m.address)) .. "\n\n" .. m.message,
      note = "message from " .. m.address .. (m.name and " · " .. m.name:gsub(" %(session [^)]*%)$", "") or ""),
      received = true,
    }
  end)

  den.on("session_start", function(event)
    if not event.interactive then return end
    local first = not session
    session = event.session_id
    if not first then return end
    den.tool({
      name = "message_agent",
      description = "List other coding agents running in terminals (den, pi, Claude Code and others), or send a message "
        .. "into one of them. Use only when the user asks to contact another agent or session. Messages go only to an "
        .. "agent between turns, so a busy one is not redirected; set reply true to answer the agent that last messaged "
        .. "you, even while it works. An answer arrives as a message; do not poll for it.",
      parameters = {
        type = "object",
        properties = {
          action = { type = "string", enum = { "list", "send" }, description = "list: show the live agents. "
            .. "send: deliver message to target" },
          target = { type = "string", description = "Terminal address (t86), session id or its start, or words of the "
            .. "tab, folder or title" },
          message = { type = "string", description = "Text to send. The other agent sees nothing of this conversation" },
          reply = { type = "boolean", description = "true when you answer the agent that last messaged you" },
        },
        required = { "action" },
      },
      run = function(input)
        if input.action == "send" then return send(input) end
        local list = describe_all(agents())
        return list ~= "" and list or "No other agents are running."
      end,
    })
  end)
end

report_pane()
record_tab()
message_agents()
