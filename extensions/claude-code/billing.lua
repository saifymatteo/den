-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- billing: den uses only the plan limits of the Claude subscription. It owns the stop after a reply on overage.
local time_left = require("usage").time_left
local billing = {}

-- Variables that switch Claude Code away from the subscription billing.
-- The first group refuses any value; the second are flags ("0/false/no/off" = off).
local billing_values = { "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "ANTHROPIC_FOUNDRY_API_KEY" }
local billing_flags = { "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY" }

local function flag_on(value)
  local v = value and value:gsub("^%s+", ""):gsub("%s+$", ""):lower()
  return v ~= nil and v ~= "" and v ~= "0" and v ~= "false" and v ~= "no" and v ~= "off"
end

-- After a reply on overage billing den sends nothing more until this time (ms since the epoch): the event
-- comes with the billed reply, so the next request would cost again. Without a reset time it is
-- math.huge, and /reload clears it.
local overage_until = 0

local function overage_allowed() return flag_on(den.env("DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS")) end

local function overage_error()
  local wait = "Wait for the limit to reset"
  if overage_until == math.huge then
    wait = wait .. ", then run /reload"
  elseif overage_until > den.now() then
    wait = wait .. " in " .. time_left(overage_until / 1000)
  end
  error("claude-code: the plan limit is used up, and Claude bills requests as overage (usage credits); den stops. "
    .. wait .. ", or switch to another provider with /model. To allow usage credits, put "
    .. "DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1 into ~/.den/.env and run /reload.", 0)
end

--- Refuses a request that Claude would not bill to the plan.
function billing.check()
  for _, name in ipairs(billing_values) do
    local value = den.env(name)
    if value and value ~= "" then
      error("claude-code: " .. name .. " is set; it changes the billing away from the Claude subscription. Unset it.", 0)
    end
  end
  for _, name in ipairs(billing_flags) do
    if flag_on(den.env(name)) then
      error("claude-code: " .. name .. " is set; it changes the billing away from the Claude subscription. Unset it.", 0)
    end
  end
  if den.now() < overage_until and not overage_allowed() then overage_error() end
end

--- Takes the rate_limit_info of a reply. Raises when Claude billed it as overage, and stops the next requests.
function billing.after_reply(info)
  if not (info and info.isUsingOverage) or overage_allowed() then return end
  local resets_at = tonumber(info.resetsAt)
  overage_until = resets_at and resets_at * 1000 or math.huge
  overage_error()
end

-- Anthropic reroutes some requests to usage credits with these messages.
local function usage_credits_rejection(message)
  local m = message:lower()
  return m:find("third-party apps now draw from your extra usage", 1, true) or m:find("out of extra usage", 1, true)
    or m:find("draw from your usage credits", 1, true) or m:find("draws from your usage credits", 1, true)
end

--- The error for a message of the upstream that asks for usage credits; nil for any other message.
function billing.rejection(message)
  if not usage_credits_rejection(message) then return nil end
  return "Claude Code billing: Anthropic did not accept this request on your Claude plan limits and wants to charge "
    .. "it to usage credits. Den will not retry it. To allow usage credits, set DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1. "
    .. "Original error: " .. message
end

return billing
