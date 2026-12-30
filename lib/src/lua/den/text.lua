-- den.text: cuts UTF-8 text without breaking a character.
---@class den.text
local text = {}

--- The start of `s`, at most `max` bytes.
---@param s string
---@param max integer
---@return string
function text.head(s, max)
  if #s <= max then return s end
  -- A byte 10xxxxxx after the cut goes on with a character that began before it.
  while max > 0 and s:byte(max + 1) & 0xC0 == 0x80 do max = max - 1 end
  return s:sub(1, max)
end

--- The end of `s`, at most `max` bytes.
---@param s string
---@param max integer
---@return string
function text.tail(s, max)
  if #s <= max then return s end
  return (s:sub(#s - max + 1):gsub("^[\128-\191]+", ""))
end

--- The first `n` characters of `s`.
---@param s string
---@param n integer
---@return string
function text.chars(s, n)
  local ok, stop = pcall(utf8.offset, s, n + 1)
  return ok and stop and s:sub(1, stop - 1) or s
end

return text
