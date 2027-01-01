-- Bundled `context` extension: tells the model where it works.
-- before_turn adds the absolute working directory, the platform, the place of den's guides (ADR 0030)
-- and the instructions to the system prompt, and gives today's date as a message
-- (ADR 0024). Each file of instructions is a part of its own, so /context lists it. The instructions are the global
-- file (~/.den/AGENTS.md, else ~/.agents/AGENTS.md) and the one of each directory from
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

-- The working directory and its parents, the root first.
local function ancestors(cwd)
  local dirs = {}
  for at in cwd:gmatch(windows and "()[/\\]" or "()/") do dirs[#dirs + 1] = cwd:sub(1, at) end
  dirs[#dirs + 1] = cwd
  return dirs
end

local function all_instructions(cwd)
  local found = {}
  for _, dir in ipairs({ paths.den(), paths.agents() }) do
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

-- The directory of den's guides: beside the running den, as tool/package.sh packs it. Nil without them, as with `dart run`.
local function docs_dir()
  local dir = den.env("DEN_DOCS_DIR")
  if not dir then
    local root = den.executable():match("^(.*)[/\\][^/\\]+[/\\][^/\\]+$")
    dir = root and paths.join(root, "docs")
  end
  return dir and pcall(den.fs.read, paths.join(dir, "README.md")) and dir or nil
end

local function about_den(dir)
  return "You run in den, an agent harness that its user can change. Before you answer a question about den, or change what it "
    .. "does (a setting, theme, key, model, skill, MCP server or instruction, or a new tool, /command, widget or hook), read "
    .. paths.join(dir, "README.md") .. ". It leads to the guide and the file of the smallest change."
end

local cached

local function load()
  if not cached then
    local cwd = den.cwd()
    cached = { cwd = cwd, platform = den.platform(), docs = docs_dir(), files = all_instructions(cwd) }
  end
  return cached
end

-- A path for the user: a file of the working directory by its name, one of the home directory with ~.
local function short(path)
  local cwd, home = paths.join(den.cwd(), ""), paths.home()
  if path:sub(1, #cwd) == cwd then return path:sub(#cwd + 1) end
  home = home and paths.join(home, "")
  if home and path:sub(1, #home) == home then return "~" .. paths.separator .. path:sub(#home + 1) end
  return path
end

den.on("session_start", function()
  local names = {}
  for i, file in ipairs(load().files) do names[i] = short(file.path) end
  den.ui.loaded("context", names)
end)

den.on("before_turn", function()
  local cached = load()
  local environment = "Working directory: " .. cached.cwd .. "\nPlatform: " .. cached.platform
  if cached.docs then environment = environment .. "\n\n" .. about_den(cached.docs) end
  local parts = { { title = "environment", text = environment } }
  for _, file in ipairs(cached.files) do
    parts[#parts + 1] = { title = short(file.path), text = "Project instructions (" .. file.path .. "):\n" .. file.text }
  end
  return { parts = parts }
end, { preview = true })

-- The date changes in a long session, so it is no part of the system prompt.
den.on("before_turn", function(event)
  local today = "Today's date: " .. den.date()
  local sent = event.sent or {}
  if sent[#sent] ~= today then return { message = today } end
end, { preview = true })
