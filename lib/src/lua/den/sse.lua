-- den.sse: reads a stream of server-sent events (text/event-stream), such as the answer of a model API.
---@class den.sse
local sse = {}

--- Returns a function for one stream. Give it each chunk of the body, split anywhere. It returns a list with the
--- data of each event that the chunk completes: the text of its `data:` lines, joined with "\n". Lines end in LF
--- or CRLF. Other fields and events without data are left out; "[DONE]" of the OpenAI format is data too.
---@return fun(chunk: string): string[]
function sse.reader()
  local rest, data = "", {}
  return function(chunk)
    local text, from, events = rest .. chunk, 1, {}
    while true do
      local stop = text:find("\n", from, true)
      if not stop then break end
      local line = text:sub(from, stop - 1):gsub("\r$", "")
      from = stop + 1
      if line ~= "" then
        data[#data + 1] = line:match("^data: ?(.*)$")
      else
        local event = table.concat(data, "\n")
        if event ~= "" then events[#events + 1] = event end
        data = {}
      end
    end
    rest = text:sub(from)
    return events
  end
end

return sse
