-- Bundled `read` tool: returns the lines of a text file, with an optional
-- 1-based line offset and a line limit.

den.tool({
  name = "read",
  description = "Read a text file. Use offset (first line, 1-based) and limit (line count) for large files.",
  parameters = {
    type = "object",
    properties = {
      path = { type = "string", description = "File path, relative to the working directory or absolute" },
      offset = { type = "integer", description = "First line to return, 1-based" },
      limit = { type = "integer", description = "Maximum number of lines to return" },
    },
    required = { "path" },
  },
  run = function(input)
    if type(input.path) ~= "string" then error("read: path is required", 0) end
    local text = den.fs.read(input.path)
    local offset, limit = input.offset or 1, input.limit
    if offset < 1 then error("read: offset must be 1 or more", 0) end
    if limit and limit < 0 then error("read: limit must be 0 or more", 0) end
    if offset == 1 and not limit then return text end

    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line end
    if text:sub(-1) == "\n" then lines[#lines] = nil end
    local last = limit and math.min(#lines, offset + limit - 1) or #lines
    local out = {}
    for i = offset, last do out[#out + 1] = lines[i] end
    local result = table.concat(out, "\n")
    if last < #lines then
      result = result .. string.format("\n[lines %d-%d of %d; use offset %d to continue]", offset, last, #lines, last + 1)
    end
    return result
  end,
})
