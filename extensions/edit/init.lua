-- Bundled `edit` tool: exact text replacement. Each oldText must match
-- exactly once in the original file, and matches must not overlap. On any
-- error the file stays unchanged. CRLF files stay CRLF.

local function fail(message) return { content = "edit: " .. message, is_error = true } end

-- Start positions of every plain-text match of `needle` in `text`.
local function find_all(text, needle)
  local found, from = {}, 1
  while true do
    local i = text:find(needle, from, true)
    if not i then return found end
    found[#found + 1] = i
    from = i + 1
  end
end

den.tool({
  name = "edit",
  description = "Edit a file by exact text replacement. This is the way to change an existing file, not a shell command or a "
    .. "script. Each oldText must match exactly once in the original file; edits must not overlap.",
  parameters = {
    type = "object",
    properties = {
      path = { type = "string", description = "File path, relative to the working directory or absolute" },
      edits = {
        type = "array",
        description = "Replacements, each matched against the original file",
        items = {
          type = "object",
          properties = {
            oldText = { type = "string", description = "Exact text to replace; must be unique in the file" },
            newText = { type = "string", description = "Replacement text" },
          },
          required = { "oldText", "newText" },
        },
      },
    },
    required = { "path", "edits" },
  },
  run = function(input)
    if type(input.path) ~= "string" then return fail("path is required") end
    if type(input.edits) ~= "table" or #input.edits == 0 then return fail("edits must be a non-empty array") end

    local original = den.fs.read(input.path)
    local crlf = original:find("\r\n", 1, true) ~= nil
    local text = crlf and original:gsub("\r\n", "\n") or original

    local spans = {}
    for n, e in ipairs(input.edits) do
      if type(e.oldText) ~= "string" or e.oldText == "" then return fail(string.format("edit %d: oldText is required", n)) end
      if type(e.newText) ~= "string" then return fail(string.format("edit %d: newText is required", n)) end
      local old, new = e.oldText:gsub("\r\n", "\n"), e.newText:gsub("\r\n", "\n")
      local found = find_all(text, old)
      if #found == 0 then return fail(string.format("edit %d: oldText not found in %s", n, input.path)) end
      if #found > 1 then
        return fail(string.format("edit %d: oldText matches %d times in %s; add context to make it unique", n, #found, input.path))
      end
      spans[#spans + 1] = { first = found[1], last = found[1] + #old - 1, new = new, n = n }
    end

    table.sort(spans, function(a, b) return a.first < b.first end)
    local out, pos = {}, 1
    for i, s in ipairs(spans) do
      if i > 1 and s.first <= spans[i - 1].last then
        return fail(string.format("edits %d and %d overlap", spans[i - 1].n, s.n))
      end
      out[#out + 1] = text:sub(pos, s.first - 1)
      out[#out + 1] = s.new
      pos = s.last + 1
    end
    out[#out + 1] = text:sub(pos)

    local result = table.concat(out)
    if crlf then result = result:gsub("\n", "\r\n") end
    den.fs.write(input.path, result)
    return string.format("Applied %d edit(s) to %s", #spans, input.path)
  end,
})
