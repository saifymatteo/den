-- Bundled `bash` tool: runs a shell command in the working directory and
-- returns its output (stdout and stderr, in arrival order) and exit code.
-- Output streams to clients while the command runs.
-- With `background` the call returns at once with a job number. When the job
-- ends, a prompt tells the model; it reads the output with `job`. The prompt
-- holds no output, because only tool results pass through `redact`. A status item shows the
-- running jobs, and /jobs is a list of all, with their output.

local cut = require("den.text")

local default_timeout, max_timeout = 120, 3600
-- Bytes of output kept in the result; the tail is kept, the head is cut.
local max_output = 50 * 1024

-- Linux and macOS: bash. Windows: Git Bash, else PowerShell. The bash.exe in
-- System32 and WindowsApps starts WSL, so it is skipped.
local function find_shell()
  if den.platform() ~= "windows" then
    return den.proc.which("bash") or "/bin/sh", { "-c" }, "bash"
  end
  local bash = den.proc.which("bash")
  if bash and not bash:lower():find("\\windows\\") and not bash:lower():find("windowsapps") then
    return bash, { "-c" }, "bash"
  end
  local git = den.proc.which("git")
  if git then
    local candidate = git:gsub("\\[^\\]+\\[^\\]+$", "\\bin\\bash.exe")
    if den.proc.which(candidate) then return candidate, { "-c" }, "bash" end
  end
  return den.proc.which("pwsh") or "powershell", { "-NoProfile", "-NonInteractive", "-Command" }, "PowerShell"
end

local shell, shell_args, shell_name = find_shell()

-- Collects output and keeps its last max_output bytes.
local function collector()
  local c = { output = "", cut = 0 }
  local function keep_tail()
    local tail = cut.tail(c.output, max_output)
    c.cut = c.cut + #c.output - #tail
    c.output = tail
  end
  function c:add(data)
    self.output = self.output .. data
    if #self.output > 2 * max_output then keep_tail() end
  end
  -- The output with a note on the cut part, then `note` on its own line.
  function c:text(note)
    if #self.output > max_output then keep_tail() end
    local text = self.output
    if self.cut > 0 then text = string.format("[%d bytes of output cut; the end is kept]\n", self.cut) .. text end
    if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end
    return text .. note
  end
  return c
end

local function exit_note(exit, timeout, killed)
  if exit.timed_out then return string.format("[timed out after %d s; the command was killed]", timeout) end
  if exit.killed then return killed end
  return string.format("[exit code %d]", exit.exit)
end

local function failed(exit) return exit.exit ~= 0 or exit.killed end

---------------------------------------------------------------- background jobs

-- Jobs by number. A finished job stays until max_finished later ones have ended.
local jobs, last_job, finished, max_finished = {}, 0, {}, 20
local session, interactive
-- The jobs that the user stopped in /jobs since the last turn began: the model knows nothing of it yet.
local stopped_by_user = {}

-- The first line of `text`, at most `max` characters.
local function first_line(text, max)
  local line = text:match("^%s*([^\r\n]*)")
  local start = cut.chars(line, max)
  return start == line and line or start .. "…"
end

-- The numbers of the jobs that run, in order.
local function running_jobs()
  local running = {}
  for id, job in pairs(jobs) do
    if not job.exit then running[#running + 1] = id end
  end
  table.sort(running)
  return running
end

local function show_widget(running)
  local rows = {}
  for i, id in ipairs(running) do
    -- A widget takes 50 rows at most.
    if i > 20 then break end
    rows[i] = { mark = "⚙", color = "warning", label = id .. ": " .. first_line(jobs[id].command, 100),
      since = jobs[id].started }
  end
  den.ui.widget("jobs", { title = "Jobs", count = #running, summary = #running == 1 and "1 job" or #running .. " jobs",
    replaces = "bash", rows = rows })
end

-- A job of an earlier session still runs after /new, but its end is no news for the new one.
den.on("session_start", function(event)
  session, interactive = event.session_id, event.interactive
  stopped_by_user = {}
  show_widget(running_jobs())
end)

den.on("before_turn", function()
  if #stopped_by_user == 0 then return end
  local lines = {}
  for i, job in ipairs(stopped_by_user) do
    lines[i] = string.format("The user stopped background job %d. Command: %s", job.id, first_line(job.command, 100))
  end
  stopped_by_user = {}
  return { message = table.concat(lines, "\n") }
end)

-- Shows what runs in the background, in the widget and in the footer: one job with its command, more as a count.
local function show_running()
  local running = running_jobs()
  show_widget(running)
  local text
  if #running == 1 then
    text = string.format("⚙ job %d: %s", running[1], first_line(jobs[running[1]].command, 30))
  elseif #running > 1 then
    text = "⚙ " .. #running .. " jobs · /jobs"
  end
  den.ui.status("bash", text, { color = "warning" })
  den.ui.list_changed("jobs")
end

local function start_job(command, proc, timeout)
  last_job = last_job + 1
  local id = last_job
  local job = { command = command, proc = proc, collected = collector(), started = den.now(), timeout = timeout,
    owner = session }
  jobs[id] = job
  show_running()
  den.task(function()
    while not job.exit do
      local event = proc:read()
      if event.exit ~= nil then job.exit = event else job.collected:add(event.data) end
    end
    finished[#finished + 1] = id
    if #finished > max_finished then jobs[table.remove(finished, 1)] = nil end
    show_running()
    if job.stopped or job.owner ~= session then return end
    -- The text starts with the title, so the transcript shows it once.
    local title = string.format("Background job %d ended after %d s: %s", id, (den.now() - job.started) // 1000,
      exit_note(job.exit, timeout, "[killed]"))
    den.prompt(string.format("%s\nCommand: %s\nThis is an automatic message. "
      .. "Call bash with {\"job\": %d} to read the output.", title, first_line(command, 100), id), { label = title })
  end)
  return id
end

local function job_result(id, stop)
  local job = jobs[id]
  if not job then error("bash: no job " .. tostring(id), 0) end
  if stop and not job.exit then
    job.stopped = true
    -- The job may end by itself just now; its task sees the exit in both cases.
    pcall(job.proc.kill, job.proc)
    while not job.exit do den.sleep(10) end
  end
  if not job.exit then
    local note = string.format("[job %d still runs, %d s]", id, (den.now() - job.started) // 1000)
    -- `redact` cannot know the first half of a secret, so a line shows when it is complete.
    local whole = collector()
    whole:add(job.collected.output:match("^.*[\r\n]") or "")
    whole.cut = job.collected.cut
    if #whole.output < #job.collected.output then note = "[the last line is not complete yet]\n" .. note end
    return whole:text(note)
  end
  return { content = job.collected:text(exit_note(job.exit, job.timeout, "[stopped]")),
    is_error = failed(job.exit) and not job.stopped }
end

---------------------------------------------------------------- /jobs

local function row_of(id, job)
  local row = { id = id, mark = "⚙", color = "warning", label = id .. ": " .. first_line(job.command, 100) }
  if not job.exit then
    row.since = job.started
    return row
  end
  row.mark, row.color = "✓", "good"
  if job.stopped then
    row.mark, row.color = "■", "dim"
  elseif failed(job.exit) then
    row.mark, row.color = "✗", "bad"
  end
  local note = exit_note(job.exit, job.timeout, "[stopped]"):sub(2, -2)
  row.values = { { text = note, color = row.color } }
  return row
end

-- The command and its output as a code block. Its fence is longer than each one in the text.
local function page_of(id)
  local result = job_result(id)
  local text = "$ " .. jobs[id].command .. "\n" .. (type(result) == "table" and result.content or result)
  local fence = "```"
  for ticks in text:gmatch("`+") do
    if #ticks >= #fence then fence = ticks .. "`" end
  end
  return fence .. "\n" .. text .. "\n" .. fence
end

den.command("jobs", function()
  local rows = {}
  for id = 1, last_job do
    if jobs[id] then rows[#rows + 1] = row_of(id, jobs[id]) end
  end
  return { title = "background jobs", empty = "no background jobs", rows = rows, actions = {
    { key = "enter", label = "output", run = function(id) return page_of(math.tointeger(tonumber(id))) end },
    { key = "ctrl+x", label = "stop", run = function(id)
      id = math.tointeger(tonumber(id))
      local job = jobs[id]
      if not job or job.exit then error("job " .. id .. " is over", 0) end
      job_result(id, true)
      if job.owner == session then stopped_by_user[#stopped_by_user + 1] = { id = id, command = job.command } end
    end },
  } }
end, { description = "The background jobs of bash, with their output" })

den.tool({
  name = "bash",
  description = "Run a shell command in the working directory. Do not read, create or change files with it (cat, sed -i, "
    .. "heredocs, scripts) when a read, write or edit tool can do that. "
    .. "Returns stdout and stderr in arrival order and the exit code. This machine uses " .. shell_name
    .. (shell_name == "PowerShell" and " (no bash found)" or "")
    .. ". Default timeout " .. default_timeout .. " s. Output above " .. (max_output // 1024)
    .. " KB keeps only the end. For a server or a long command set background: the call returns a job number at once, "
    .. "and a message tells you when the job ends. Do other work or end your turn; do not poll.",
  parameters = {
    type = "object",
    properties = {
      command = { type = "string", description = "The command to run. Needed unless job is set" },
      timeout = { type = "integer", description = "Timeout in seconds (default " .. default_timeout
        .. "; none in the background)" },
      background = { type = "boolean", description = "Run as a background job" },
      job = { type = "integer", description = "Return the output of this background job so far, in place of a command" },
      stop = { type = "boolean", description = "With job: stop it first" },
    },
  },
  run = function(input, call)
    if input.job then return job_result(input.job, input.stop) end
    if type(input.command) ~= "string" or input.command == "" then error("bash: command is required", 0) end
    if input.background and not interactive then
      error("bash: no background jobs in a headless run: den exits at the end of the turn. "
        .. "Run the command with a timeout", 0)
    end
    local timeout = input.timeout or not input.background and default_timeout or nil
    if timeout and (timeout < 1 or timeout > max_timeout) then
      error("bash: timeout must be 1 to " .. max_timeout .. " s", 0)
    end

    local args = {}
    for i, a in ipairs(shell_args) do args[i] = a end
    args[#args + 1] = input.command
    local proc = den.proc.spawn({ cmd = shell, args = args, timeout = timeout and timeout * 1000,
      background = input.background })
    proc:close_stdin()
    if input.background then
      return string.format("[job %d started]", start_job(input.command, proc, timeout))
    end

    local collected, exit = collector(), nil
    while not exit do
      local event = proc:read()
      if event.exit ~= nil then
        exit = event
      else
        call.output(event.data)
        collected:add(event.data)
      end
    end
    return { content = collected:text(exit_note(exit, timeout, "[killed: cancelled]")), is_error = failed(exit) }
  end,
})
