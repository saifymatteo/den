-- den.frontmatter: reads the fields at the top of a Markdown file, between two lines "---".
---@class den.frontmatter
local frontmatter = {}

local function unquote(value)
  local inner = value:match('^"(.*)"$')
  if inner then return (inner:gsub('\\(["\\])', "%1")) end
  inner = value:match("^'(.*)'$")
  if inner then return (inner:gsub("''", "'")) end
  return (value:gsub("%s+#.*$", ""))
end

--- Returns the fields as {name = text} and the text after them, with LF line ends; nil without frontmatter.
--- It reads a small part of YAML: top-level fields with a plain, quoted or block (> and |) value. An indented line
--- continues the value, and one space joins the lines, also in a | block. Each value is a text: "true", "3".
---@param text string
---@return table<string, string>? fields
---@return string? body
function frontmatter.parse(text)
  text = text:gsub("\r\n", "\n")
  local head, body = text:match("^%-%-%-\n(.-)\n%-%-%-[ \t]*\n?(.*)$")
  if not head then return nil end
  local fields, blocks, key = {}, {}, nil
  for line in (head .. "\n"):gmatch("(.-)\n") do
    local name, value = line:match("^([%w_%-]+):%s*(.-)%s*$")
    if name then
      key = name
      blocks[key] = value:match("^[>|][%+%-]?$") ~= nil
      fields[key] = blocks[key] and "" or value
    elseif key and line:match("^%s+%S") then
      local more = line:match("^%s+(.-)%s*$")
      fields[key] = fields[key] == "" and more or fields[key] .. " " .. more
    end
  end
  for name, value in pairs(fields) do
    -- Quotes and "#" are plain text in a block.
    if not blocks[name] then fields[name] = unquote(value) end
  end
  return fields, body
end

return frontmatter
