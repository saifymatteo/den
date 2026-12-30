-- Bundled `context` extension: tells the model where it works.
-- before_turn adds the absolute working directory, the platform
-- and the instructions to the system prompt, and gives today's date as a message
-- (ADR 0024). The instructions are the global
-- file (~/.den/AGENTS.md, else the one of pi) and the one of each directory from
-- the root down to the working directory, so the nearest comes last. In each
-- directory AGENTS.md wins over CLAUDE.md. The files are read once per load.

local paths = require("den.paths")
local windows = den.platform() == "windows"

local function read_instructions(dir)
  for _, name in ipairs({ "AGENTS.md", "CLAUDE.md" }) do
    local path = paths.join(dir, name)
    local ok, text = pcall(den.fs.read, path)
    if ok then return { path = path, text = text } end
  end
end

local function global_dirs()
  local dirs = { paths.den() }
  dirs[#dirs + 1] = paths.pi()
  return dirs
end

-- The working directory and its parents, the root first.
local function ancestors(cwd)
  local dirs = {}
  for at in cwd:gmatch(windows and "()[/\\]" or "()/") do dirs[#dirs + 1] = cwd:sub(1, at) end
  dirs[#dirs + 1] = cwd
  return dirs
end

local function all_instructions(cwd)
  local found = {}
  for _, dir in ipairs(global_dirs()) do
    local file = read_instructions(dir)
    if file then
      found[1] = file
      break
    end
  end
  for _, dir in ipairs(ancestors(cwd)) do
    local file = read_instructions(dir)
    if file and not (found[1] and found[1].path == file.path) then found[#found + 1] = file end
  end
  return found
end

local cached

den.on("before_turn", function()
  if not cached then
    local cwd = den.cwd()
    cached = { cwd = cwd, platform = den.platform(), files = all_instructions(cwd) }
  end
  local parts = {
    "Working directory: " .. cached.cwd .. "\nPlatform: " .. cached.platform,
  }
  for _, file in ipairs(cached.files) do
    parts[#parts + 1] = "Project instructions (" .. file.path .. "):\n" .. file.text
  end
  return table.concat(parts, "\n\n")
end, { preview = true })

-- The date changes in a long session, so it is no part of the system prompt.
den.on("before_turn", function(event)
  local today = "Today's date: " .. den.date()
  local sent = event.sent or {}
  if sent[#sent] ~= today then return { message = today } end
end, { preview = true })
