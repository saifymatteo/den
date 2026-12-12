-- Bundled `context` extension: tells the model where it works.
-- before_turn adds the absolute working directory, the platform, today's date
-- and the project instructions (AGENTS.md, else CLAUDE.md) to the system prompt.
-- The files are read once per session and cached.

local cached

local function read_instructions(cwd)
  for _, name in ipairs({ "AGENTS.md", "CLAUDE.md" }) do
    local ok, text = pcall(den.fs.read, cwd .. "/" .. name)
    if ok then return name, text end
  end
end

den.on("before_turn", function()
  if not cached then
    local cwd = den.cwd()
    local name, text = read_instructions(cwd)
    cached = { cwd = cwd, platform = den.platform(), name = name, text = text }
  end
  local parts = {
    "Working directory: " .. cached.cwd .. "\nPlatform: " .. cached.platform .. "\nToday's date: " .. den.date(),
  }
  if cached.name then parts[#parts + 1] = "Project instructions (" .. cached.name .. "):\n" .. cached.text end
  return table.concat(parts, "\n\n")
end)
