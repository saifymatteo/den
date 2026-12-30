-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- tools: den's tools and the thinking level in the form that Claude Code and the API take. Pure functions.
local wire = require("wire")
local json = den.json
local prefix = wire.prefix
local tools = {}

-- transcript.ts withoutNullVariant.
local function without_null_variant(schema)
  if type(schema) ~= "table" or schema == json.null then return schema end
  local out = {}
  for k, v in pairs(schema) do out[k] = without_null_variant(v) end
  setmetatable(out, getmetatable(schema))
  if #schema > 0 then return out end
  if type(out.type) == "table" and #out.type > 0 then
    local remaining = {}
    for _, t in ipairs(out.type) do
      if t ~= "null" then remaining[#remaining + 1] = t end
    end
    if #remaining ~= #out.type then out.type = #remaining == 1 and remaining[1] or remaining end
  end
  if type(out.anyOf) == "table" and #out.anyOf > 0 then
    local non_null = {}
    for _, branch in ipairs(out.anyOf) do
      if not (type(branch) == "table" and branch.type == "null") then non_null[#non_null + 1] = branch end
    end
    if #non_null == 1 and #non_null ~= #out.anyOf then
      local replacement = non_null[1]
      out.anyOf = nil
      if type(replacement) == "table" then
        for k, v in pairs(replacement) do out[k] = v end
      end
    end
  end
  return out
end

-- transcript.ts normalizeInputSchema.
local function normalize_schema(schema)
  local out = without_null_variant(type(schema) == "table" and schema or {})
  for _, key in ipairs({ "oneOf", "allOf", "anyOf" }) do out[key] = nil end
  if not out.type then out.type = "object" end
  if out.type == "object" and type(out.properties) ~= "table" then out.properties = {} end
  return out
end

--- Normalised copies of den's tools, and the same as native tools for the extra
--- body (transcript.ts prepareTools). Refuses names that are not unique ASCII identifiers.
function tools.prepare(list)
  -- Decoded lists stay lists when empty: a summary call has no tools, and Claude Code rejects `{}`.
  local seen, prepared, native = {}, json.decode("[]"), json.decode("[]")
  for _, tool in ipairs(list or {}) do
    if type(tool.name) ~= "string" or not tool.name:match("^[A-Za-z0-9_%-]+$") or #tool.name > 50 or seen[tool.name] then
      error("claude-code: Claude Code tool names must be unique ASCII identifiers of at most 50 characters"
        .. " (" .. tostring(tool.name):sub(1, 60) .. ")", 0)
    end
    seen[tool.name] = true
    local schema = normalize_schema(tool.parameters)
    prepared[#prepared + 1] = { name = tool.name, description = tool.description, parameters = schema }
    native[#native + 1] = { name = prefix .. tool.name, description = tool.description, input_schema = schema }
  end
  return prepared, native
end

-- Thinking support by model (model-catalog.ts supportsAdaptiveThinking,
-- supportsDisabledThinking): Haiku has no adaptive thinking and accepts
-- `disabled`; any other model is assumed adaptive and rejects `disabled`.
local function supports_adaptive(model)
  return not (model or ""):lower():find("haiku", 1, true)
end

-- Thinking level to effort (transcript.ts buildExtraBody). `off` takes pi's no-reasoning
-- branch, which hides the thinking. `medium` (the default) has the effort of that branch,
-- but shows the thinking.
local efforts = { minimal = "low", low = "low", medium = "low", high = "high", xhigh = "xhigh" }

--- transcript.ts buildExtraBody. A model without adaptive thinking (Haiku) keeps
--- thinking disabled at every level: it accepts no effort.
function tools.extra_body(model, native_tools, level)
  local body = { tools = native_tools }
  local effort = efforts[level]
  if effort and supports_adaptive(model) then
    body.thinking = { type = "adaptive", display = "summarized" }
    body.output_config = { effort = effort }
  elseif supports_adaptive(model) then
    body.thinking = { type = "adaptive" }
    body.output_config = { effort = "low" }
  else
    body.thinking = { type = "disabled" }
    body.context_management = json.decode('{"edits":[]}')
  end
  return body
end

-- Native tool changes (transcript.ts NATIVE_TOOL_CHANGES_BETA, model-catalog.ts
-- supportsNativeToolChanges). pi reads the support from pi-ai's model data; den keeps
-- a table of the models that accept the beta (those with supportsMidConvoToolChanges).
tools.change_beta = "mid-conversation-tool-changes-2026-07-01"

-- Aliases as the installed Claude Code resolves them (checked with `claude -p --model <alias>`, 2026-12-28).
local model_aliases = { sonnet = "claude-sonnet-5-6", haiku = "claude-haiku-5-5",
  ["claude-haiku-4-5"] = "claude-haiku-4-5-20251001", opus = "claude-opus-5-6", fable = "claude-fable-5-2" }
local native_tool_change_models = { ["claude-fable-5"] = true, ["claude-fable-5-1"] = true, ["claude-fable-5-2"] = true,
  ["claude-haiku-5-5"] = true, ["claude-opus-4-8"] = true, ["claude-opus-5"] = true, ["claude-opus-5-5"] = true,
  ["claude-opus-5-6"] = true, ["claude-sonnet-5-5"] = true, ["claude-sonnet-5-6"] = true }

--- Whether the model takes changes of the tools and the prompt in the middle of a conversation.
function tools.supports_changes(model)
  -- Without --model the model is unknown: stay on today's behaviour.
  if not model then return false end
  local id = model:gsub("%[1m%]$", "")
  if id == "default" then id = model_aliases.opus end
  return native_tool_change_models[model_aliases[id] or id] == true
end

--- transcript.ts DEFERRED_TOOL_PLACEHOLDER. Decoded, so the keys keep their order.
function tools.deferred_placeholder()
  return json.decode('{"name":"__den_deferred_placeholder__","description":"Reserved placeholder. Never available. '
    .. 'Never call this.","input_schema":{"type":"object","properties":{},"required":[]},"defer_loading":true}')
end

return tools
