-- Bundled `bash` tool: runs a shell command in the working directory and
-- returns its output (stdout and stderr, in arrival order) and exit code.
-- Output streams to clients while the command runs.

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

den.tool({
  name = "bash",
  description = "Run a shell command in the working directory. Returns stdout and stderr in arrival order and the exit code. "
    .. "This machine uses " .. shell_name .. (shell_name == "PowerShell" and " (no bash found)" or "")
    .. ". Default timeout " .. default_timeout .. " s. Output above " .. (max_output // 1024)
    .. " KB keeps only the end.",
  parameters = {
    type = "object",
    properties = {
      command = { type = "string", description = "The command to run" },
      timeout = { type = "integer", description = "Timeout in seconds (default " .. default_timeout .. ")" },
    },
    required = { "command" },
  },
  run = function(input, call)
    if type(input.command) ~= "string" or input.command == "" then error("bash: command is required", 0) end
    local timeout = input.timeout or default_timeout
    if timeout < 1 or timeout > max_timeout then error("bash: timeout must be 1 to " .. max_timeout .. " s", 0) end

    local args = {}
    for i, a in ipairs(shell_args) do args[i] = a end
    args[#args + 1] = input.command
    local proc = den.proc.spawn({ cmd = shell, args = args, timeout = timeout * 1000 })
    proc:close_stdin()

    local output, cut = "", 0
    -- Keeps the last max_output bytes, starting on a whole UTF-8 character.
    local function keep_tail()
      local tail = output:sub(-max_output):gsub("^[\128-\191]+", "")
      cut = cut + #output - #tail
      output = tail
    end
    local exit
    while true do
      local event = proc:read()
      if event.exit ~= nil then exit = event break end
      call.output(event.data)
      output = output .. event.data
      if #output > 2 * max_output then keep_tail() end
    end
    if #output > max_output then keep_tail() end

    local notes = {}
    if cut > 0 then notes[#notes + 1] = string.format("[%d bytes of output cut; the end is kept]", cut) end
    if exit.timed_out then
      notes[#notes + 1] = string.format("[timed out after %d s; the command was killed]", timeout)
    elseif exit.killed then
      notes[#notes + 1] = "[killed: cancelled]"
    else
      notes[#notes + 1] = string.format("[exit code %d]", exit.exit)
    end
    if cut > 0 then output = table.remove(notes, 1) .. "\n" .. output end
    if output ~= "" and output:sub(-1) ~= "\n" then output = output .. "\n" end
    return { content = output .. table.concat(notes, "\n"), is_error = exit.exit ~= 0 or exit.killed }
  end,
})
