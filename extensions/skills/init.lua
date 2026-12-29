-- Bundled `skills` extension: Agent Skills (https://agentskills.io), as in pi.
-- A skill is a directory with a SKILL.md: frontmatter (name, description), then instructions.
-- before_turn lists the skills in the system prompt; the model reads a SKILL.md when a task
-- matches. /skill:<name> [request] sends the instructions at once; inside a prompt, it adds them. A skill with
-- `disable-model-invocation: true` has only the command.
--
-- Places, the first skill of a name wins: .agents/skills of the working directory and its parents
-- up to the repository root, ~/.den/skills, skills in pi's agent directory, ~/.agents/skills.
-- A "-<path>" entry in the `skills` list of pi's settings.json turns off the global skill at that path; a
-- relative path counts in each global place.
-- The skills are read once per load; /reload reads them again.

local windows = den.platform() == "windows"
local sep = windows and "\\" or "/"
local function join(...) return table.concat({ ... }, sep) end

local function unquote(value)
  local inner = value:match('^"(.*)"$')
  if inner then return (inner:gsub('\\(["\\])', "%1")) end
  inner = value:match("^'(.*)'$")
  if inner then return (inner:gsub("''", "'")) end
  return (value:gsub("%s+#.*$", ""))
end

-- The top-level text fields of the frontmatter, and the instructions after it. Reads the part of
-- YAML that skills use: plain, quoted and block (> and |) values; an indented line continues a value.
local function parse(text)
  text = text:gsub("\r\n", "\n")
  local head, body = text:match("^%-%-%-\n(.-)\n%-%-%-[ \t]*\n?(.*)$")
  if not head then return nil end
  local fields, key = {}, nil
  for line in (head .. "\n"):gmatch("(.-)\n") do
    local name, value = line:match("^([%w_%-]+):%s*(.-)%s*$")
    if name then
      key = name
      fields[key] = value:match("^[>|][%+%-]?$") and "" or value
    elseif key and line:match("^%s+%S") then
      local more = line:match("^%s+(.-)%s*$")
      fields[key] = fields[key] == "" and more or fields[key] .. " " .. more
    end
  end
  for k, v in pairs(fields) do fields[k] = unquote(v) end
  return fields, body
end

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
  local home = den.env("HOME") or den.env("USERPROFILE")
  local pi = den.env("PI_CODING_AGENT_DIR")
  if not pi or pi == "" then pi = home and join(home, ".pi", "agent") end
  if home then dirs[#dirs + 1] = join(home, ".den", "skills") end
  if pi then dirs[#dirs + 1] = join(pi, "skills") end
  if home then dirs[#dirs + 1] = join(home, ".agents", "skills") end
  return dirs, project, pi, home
end

-- Whether pi's settings turn off the global skill in a directory: a function of its path.
local function turned_off(pi, home)
  local full, ends = {}, {}
  local ok, settings = pcall(function() return den.json.decode(den.fs.read(join(pi, "settings.json"))) end)
  local list = ok and type(settings) == "table" and settings.skills
  for _, entry in ipairs(type(list) == "table" and list or {}) do
    local path = type(entry) == "string" and entry:match("^%-(.+)$")
    if path then
      path = path:gsub("[/\\]SKILL%.md$", ""):gsub("[/\\]+$", ""):gsub("[/\\]", sep)
      if path:sub(1, 1) == "~" and home then path = home .. path:sub(2) end
      local absolute = path:match("^[/\\]") or path:match("^%a:")
      if absolute then full[path] = true else ends[#ends + 1] = sep .. path end
    end
  end
  return function(dir)
    if full[dir] then return true end
    for _, tail in ipairs(ends) do
      if dir:sub(-#tail) == tail then return true end
    end
    return false
  end
end

local skills, by_name = {}, {}

local function load_skill(dir, dir_name)
  local path = join(dir, "SKILL.md")
  local ok, text = pcall(den.fs.read, path)
  if not ok then return end
  local fields = parse(text)
  if not fields then return end
  local name, description = fields.name or dir_name, fields.description
  if not name:match("^[%w_%-]+$") or not description or description == "" then return end
  if by_name[name] then return end
  local skill = { name = name, description = description, path = path, dir = dir,
    hidden = fields["disable-model-invocation"] == "true" }
  by_name[name] = skill
  skills[#skills + 1] = skill
end

local dirs, project, pi, home = places()
local off = pi and turned_off(pi, home)
for i, dir in ipairs(dirs) do
  local ok, entries = pcall(den.fs.list, dir)
  for _, entry in ipairs(ok and entries or {}) do
    local path = join(dir, entry.name)
    if entry.type == "dir" and not (i > project and off and off(path)) then load_skill(path, entry.name) end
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
  end, { description = skill.description, inline = true })
end
