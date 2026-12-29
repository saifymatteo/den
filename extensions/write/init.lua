-- Bundled `write` tool: creates or replaces a file with the given text.

den.tool({
  name = "write",
  description = "Create or overwrite a file with the given content. This is the way to create a file, not a "
    .. "shell command. Creates parent directories.",
  parameters = {
    type = "object",
    properties = {
      path = { type = "string", description = "File path, relative to the working directory or absolute" },
      content = { type = "string", description = "The whole new content of the file" },
    },
    required = { "path", "content" },
  },
  run = function(input)
    if type(input.path) ~= "string" then error("write: path is required", 0) end
    if type(input.content) ~= "string" then error("write: content is required", 0) end
    den.fs.write(input.path, input.content)
    return string.format("Wrote %d bytes to %s", #input.content, input.path)
  end,
})
