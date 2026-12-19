-- den-look: Matteo's pi look on top of the look APIs (ADR 0004): tinted
-- prompt bands, framed code blocks with a language label, tool groups as
-- framed cards, time and duration under each reply, and pi's `● READY 〉 model · level`
-- status in the rule above the input.
-- Run den with `--disable den-look` for the plain default look.

local state, model = "READY", {}

-- pi's dark theme (pi-atelier roles): READY thinkingLow, WORKING mdHeading,
-- model and level accent. Nerd Font glyphs as in pi-atelier's footer.
local colors = { READY = "#5489a4", WORKING = "#cd9a22", accent = "#a798d7", sep = "#768186" }

-- Three bar items, so each has its own color.
local function bar()
  local name = model.model or model.provider or "?"
  den.ui.status("den-look", "● " .. state, { position = "bar", color = colors[state] })
  den.ui.status("den-look.sep", "\u{3009}", { position = "bar", color = colors.sep })
  den.ui.status("den-look.model", "\u{eb08} " .. name .. " · \u{f0eb} " .. (model.level or "?"),
    { position = "bar", color = colors.accent })
end

local function follow(event)
  model = { provider = event.provider, model = event.model, level = event.level }
  bar()
end

-- Host functions are served from session_start on, not while the extension loads.
den.on("session_start", function(event)
  den.ui.style({
    prompt = { background = "#2a2f3a", color = "#e6e6e6" },
    code = { border = "rounded", color = "#626875", label = true },
    reply = { time = true },
    tool = { border = "rounded", color = "#d79921" },
  })
  state = "READY"
  follow(event)
end)
den.on("model", follow)
den.on("before_turn", function()
  state = "WORKING"
  bar()
end)
den.on("stop", function()
  state = "READY"
  bar()
end)
