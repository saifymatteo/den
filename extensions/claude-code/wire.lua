-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- wire: the shapes of a Messages request that several parts build. Pure functions.
local json = den.json
local wire = {}

-- What Claude Code puts before the name of a tool of the MCP server "den".
wire.prefix = "mcp__den__"

--- The name of a tool as den knows it.
function wire.strip_prefix(name)
  local prefix = wire.prefix
  return name:sub(1, #prefix) == prefix and name:sub(#prefix + 1) or name
end

--- A deep copy that keeps the order of the keys.
function wire.clone(value)
  if type(value) ~= "table" or value == json.null then return value end
  local copy = {}
  for k, v in pairs(value) do copy[k] = wire.clone(v) end
  return setmetatable(copy, getmetatable(value))
end

--- JSON with sorted keys, to compare values.
function wire.canonical_json(value)
  if value == json.null then return "null" end
  if type(value) ~= "table" then return json.encode(value) end
  if #value > 0 or next(value) == nil then
    local parts = {}
    for i, item in ipairs(value) do parts[i] = wire.canonical_json(item) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(value) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  local parts = {}
  for i, k in ipairs(keys) do parts[i] = json.encode(k) .. ":" .. wire.canonical_json(value[k]) end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- Decoded, so the keys keep the order Claude Code writes: type, then ttl.
function wire.breakpoint() return json.decode('{"type":"ephemeral","ttl":"1h"}') end

-- Blocks are built from decoded templates, so their keys keep the order Claude
-- Code writes (type first): the encoder sorts only keys it has not seen.
function wire.text_block(text)
  local block = json.decode('{"type":"text","text":""}')
  block.text = text
  return block
end

function wire.is_block(value) return type(value) == "table" and value ~= json.null end

return wire
