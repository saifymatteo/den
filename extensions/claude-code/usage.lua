-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- usage: the Claude usage, as status item and widget. It owns the last known usage and what shows of it.
local usage = {}

local last -- the rate_limit_info that came last
local shown -- the text of the status item, nil while it is hidden

--- "2h18m", "3d4h" or "5m" until `resets_at` (epoch seconds), as pi-claude-usage.
function usage.time_left(resets_at)
  local minutes = math.max(0, math.ceil((resets_at * 1000 - den.now()) / 60000))
  local d, h, m = minutes // 1440, minutes % 1440 // 60, minutes % 60
  if d > 0 then return string.format("%dd%dh", d, h) end
  if h > 0 then return string.format("%dh%02dm", h, m) end
  return m .. "m"
end

-- "Claude 5h 45% ↻2h18m · 7d 90% ↻3d4h" from a rate_limit_info, and its color:
-- red from 90% or when a limit stops the account, orange from 75%; then the rows of
-- the widget, and its summary. Nil without windows. A window whose reset passed counts as 0%.
local function usage_color(percent) return percent >= 90 and "#ff5d73" or percent >= 75 and "#ff9f43" or nil end

local function format_usage(info)
  local windows = info and info.unifiedWindows
  if type(windows) ~= "table" then return nil end
  local parts, short, rows, peak = {}, {}, {}, 0
  for _, w in ipairs({ { "five_hour", "5h" }, { "seven_day", "7d" } }) do
    local window = type(windows[w[1]]) == "table" and windows[w[1]] or {}
    local percent, resets_at = tonumber(window.utilization), tonumber(window.resetsAt)
    if percent then
      percent = math.floor(percent * 100 + 0.5)
      local left = ""
      if resets_at and resets_at * 1000 <= den.now() then
        percent = 0
      elseif resets_at then
        left = " ↻" .. usage.time_left(resets_at)
      end
      peak = math.max(peak, percent)
      parts[#parts + 1] = string.format("%s %d%%%s", w[2], percent, left)
      short[#short + 1] = string.format("%s %d%%", w[2], percent)
      rows[#rows + 1] = { label = w[2], values = { { text = percent .. "%", color = usage_color(percent) } } }
      if left ~= "" then table.insert(rows[#rows].values, (left:sub(2))) end
    end
  end
  if #parts == 0 then return nil end
  local stopped = info.status == "rejected" or info.isUsingOverage
  local color = stopped and "#ff5d73" or usage_color(peak) or "#f472b6"
  return "Claude " .. table.concat(parts, " · "), color, rows, "Claude " .. table.concat(short, " ")
end

local function show_usage_widget(color, rows, summary)
  den.ui.widget("usage", { title = "Claude usage", color = color, summary = summary, replaces = "claude-usage",
    rows = rows or {} })
end

--- Shows the empty widget at the start of a session.
function usage.start()
  if not shown then show_usage_widget() end
end

-- Shows the usage of `info`; nil removes the item. The same text shows once.
local function show_usage(info)
  local text, color, rows, summary = format_usage(info)
  if text == shown then return end
  shown = text
  show_usage_widget(color, rows, summary)
  den.ui.status("claude-usage", text, { color = color })
end

--- Takes the rate_limit_info of a reply; one without windows changes nothing.
function usage.update(info)
  if not format_usage(info) then return end
  last = info
  show_usage(info)
end

--- Hides the usage while another provider is the current one.
function usage.hide() show_usage(nil) end

--- Shows the last usage again.
function usage.show_last()
  if last then show_usage(last) end
end

return usage
