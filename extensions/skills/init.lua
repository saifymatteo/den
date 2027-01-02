-- Bundled `skills` extension: Agent Skills (https://agentskills.io).
-- A skill is a directory with a SKILL.md: frontmatter (name, description), then instructions.
-- before_turn lists the skills in the system prompt; the model reads a SKILL.md when a task
-- matches. /skill:<name> [request] sends the instructions at once; inside a prompt, it adds them. A skill with
-- `disable-model-invocation: true` has only the command.
--
-- Places, the first skill of a name wins: .agents/skills of the working directory and its parents
-- up to the repository root, ~/.den/skills, ~/.agents/skills.
-- The option `off` names skills that do not load. It never turns off one of the project.
-- The skills are read once per load; /reload reads them again.

local paths = require("den.paths")
local parse = require("den.frontmatter").parse
local join = paths.join
local windows = den.platform() == "windows"

local function exists(path)
  return (pcall(den.fs.list, path)) or (pcall(den.fs.read, path))
end

local function places()
  local dirs = {}
  local cwd = den.cwd()
  local dir = cwd
  while dir and dir ~= "" do
    dirs[#dirs + 1] = join(dir, ".agents", "skills")
    if exists(join(dir, ".git")) then break end
    dir = dir:match(windows and "^(.+)[/\\][^/\\]+$" or "^(.+)/[^/]+$")
  end
  -- Outside a repository only the working directory counts: a parent may belong to anyone.
  if not (dir and dir ~= "") then dirs = { dirs[1] } end
  local project = #dirs
  for _, dir in ipairs({ paths.den(), paths.agents() }) do dirs[#dirs + 1] = join(dir, "skills") end
  return dirs, project
end

-- The skill in the directory `dir_name` of `place`, or nil.
local function read_skill(place, dir_name)
  local dir = join(place, dir_name)
  local path = join(dir, "SKILL.md")
  local ok, text = pcall(den.fs.read, path)
  if not ok then return end
  local fields = parse(text)
  if not fields then return end
  local name, description = fields.name or dir_name, fields.description
  if not name:match("^[%w_%-]+$") or not description or description == "" then return end
  return { name = name, description = description, path = path, dir = dir, place = place,
    hidden = fields["disable-model-invocation"] == "true" }
end

local found, global_names = {}, {}
local dirs, project = places()
for i, dir in ipairs(dirs) do
  local ok, entries = pcall(den.fs.list, dir)
  for _, entry in ipairs(ok and entries or {}) do
    local skill = entry.type == "dir" and read_skill(dir, entry.name)
    if skill then
      found[#found + 1] = skill
      skill.of_project = i <= project
      if not skill.of_project then global_names[#global_names + 1] = skill.name end
    end
  end
end

local off = {}
for _, name in ipairs(den.setting("off", { choices = global_names })) do off[name] = true end

local skills, by_name = {}, {}
for _, skill in ipairs(found) do
  if not by_name[skill.name] and (skill.of_project or not off[skill.name]) then
    by_name[skill.name] = skill
    skills[#skills + 1] = skill
  end
end
table.sort(skills, function(a, b) return a.name < b.name end)

local function escape(text) return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")) end

local function listing()
  local lines = {}
  for _, skill in ipairs(skills) do
    if not skill.hidden then
      lines[#lines + 1] = "  <skill>\n    <name>" .. skill.name .. "</name>\n    <description>" .. escape(skill.description)
        .. "</description>\n    <location>" .. escape(skill.path) .. "</location>\n  </skill>"
    end
  end
  if #lines == 0 then return nil end
  return "Skills hold instructions for specific tasks. When a task matches a description, read the file at its location "
    .. "with the read tool before you start. Relative paths in it start at its directory. Where a skill says to call "
    .. "the Skill tool, read the SKILL.md of that skill.\n\n<available_skills>\n" .. table.concat(lines, "\n")
    .. "\n</available_skills>"
end

den.on("session_start", function()
  local names = {}
  for i, skill in ipairs(skills) do names[i] = { name = skill.name, from = skill.place } end
  den.ui.loaded("skills", names)
end)

local text = listing()
if text then den.on("before_turn", function() return text end, { preview = true }) end

local function instructions(skill)
  local _, body = parse(den.fs.read(skill.path))
  return '<skill name="' .. skill.name .. '" location="' .. skill.path .. '">\nRelative paths start at '
    .. skill.dir .. ".\n\n" .. (body or "") .. "\n</skill>"
end

-- `text`, then the instructions of each skill that it names as /skill:<name>, except `known`. Also
-- returns the names of the skills for the client, `known` first; nil without any.
local function with_named_skills(text, known)
  local seen, parts = { [known or ""] = true }, { text }
  local names = known and "skill " .. known
  for name in (" " .. text):gmatch("%s/skill:([%w_%-]+)") do
    if by_name[name] and not seen[name] then
      seen[name] = true
      parts[#parts + 1] = instructions(by_name[name])
      names = (names and names .. ", " or "") .. "skill " .. name
    end
  end
  return table.concat(parts, "\n\n"), names
end

den.on("prompt", function(event)
  -- The prompt of a /skill:<name> command: the command did this for the request already.
  if event.text:match("^<skill name=") then return nil end
  local text, note = with_named_skills(event.text)
  return note and { text = text, note = note } or nil
end)

for _, skill in ipairs(skills) do
  local command = "skill:" .. skill.name
  den.command(command, function(args)
    local prompt = instructions(skill)
    local request, note = with_named_skills(args, skill.name)
    if args ~= "" then prompt = prompt .. "\n\n" .. request end
    den.prompt(prompt, { label = "/" .. command .. (args ~= "" and " " .. args or ""), note = note,
      request = args ~= "" and args or nil })
  end, { description = skill.description, inline = true,
    argument = { name = "request", description = "What to do with the skill" } })
end
