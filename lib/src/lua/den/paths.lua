-- den.paths: where things are, and how to join a path. The functions that look up a directory need the `env`
-- capability of the extension.
---@class den.paths
local paths = {}

local windows = den.platform() == "windows"

--- What stands between the parts of a path: "\\" on Windows, else "/".
paths.separator = windows and "\\" or "/"
local trailing = windows and "[/\\]+$" or "/+$"

--- Joins the parts of a path, with one separator between them also when a part ends in one. It calls no host
--- function, so it works inside a gsub callback too.
---@param first string
---@param ... string
---@return string
function paths.join(first, ...)
  local path = first
  for i = 1, select("#", ...) do
    path = path:gsub(trailing, "") .. paths.separator .. (select(i, ...))
  end
  return path
end

--- The home directory of the user, or nil.
---@return string?
function paths.home() return den.env("HOME") or den.env("USERPROFILE") end

--- The directory of den in the home directory, ~/.den, or nil without a home. The data directory of the
--- running den can be another one (--data-dir): session_start has it as `data_dir`.
---@return string?
function paths.den()
  local home = paths.home()
  return home and paths.join(home, ".den")
end

--- The directory that agent tools share, ~/.agents, or nil without a home. It holds skills and AGENTS.md.
---@return string?
function paths.agents()
  local home = paths.home()
  return home and paths.join(home, ".agents")
end

--- The agent directory of pi, or nil: $PI_CODING_AGENT_DIR, else ~/.pi/agent. An empty variable counts as not set.
---@return string?
function paths.pi()
  local dir = den.env("PI_CODING_AGENT_DIR")
  if dir and dir ~= "" then return dir end
  local home = paths.home()
  return home and paths.join(home, ".pi", "agent")
end

return paths
