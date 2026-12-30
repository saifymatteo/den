-- den.mask: hides secrets that you know in a text, such as an error of a server that echoes your key.
---@class den.mask
local mask = {}

--- Returns `text` with `mark` (default "[redacted]") in place of each text of the list `secrets`. The longest
--- goes first, so a secret inside a longer one leaves no part of it. An empty secret hides nothing.
---@param text string
---@param secrets string[]
---@param mark? string
---@return string
function mask.hide(text, secrets, mark)
  mark = mark or "[redacted]"
  local longest_first = { table.unpack(secrets) }
  table.sort(longest_first, function(a, b) return #a > #b end)
  for _, secret in ipairs(longest_first) do
    local parts, from = {}, 1
    while secret ~= "" do
      local first, last = text:find(secret, from, true)
      if not first then break end
      parts[#parts + 1] = text:sub(from, first - 1) .. mark
      from = last + 1
    end
    text = table.concat(parts) .. text:sub(from)
  end
  return text
end

return mask
