-- den-look: Matteo's pi look on top of the look APIs (ADR 0004): tinted
-- prompt boxes, framed code blocks with a language label, tool groups as
-- framed cards, time and duration under each reply, and pi's `● READY > model · level`
-- status in the rule above the input.
-- Run den with `--disable den-look` for the plain default look.

local state, label, model = "READY", "READY", {}

-- The truecolor palette pi-atelier uses for a named theme (its palette.ts).
-- Nerd Font glyphs as in pi-atelier's footer.
local colors = { READY = "#6ea8fe", WORKING = "#ff9f43", accent = "#b18cff", dim = "#666666" }

-- What pi-atelier shows while a turn runs, one phrase per turn.
local phrases = { "KNEADING", "PERCOLATING", "MARINATING", "CARAMELIZING", "JULIENNING", "FLAMBÉING",
  "CHOREOGRAPHING", "MOONWALKING", "JITTERBUGGING", "SOCK-HOPPING", "BOOGIEING", "SHIMMYING", "EBBING",
  "UNDULATING", "PROPAGATING", "PHOTOSYNTHESIZING", "GERMINATING", "POLLINATING", "PONDERING", "RUMINATING",
  "COGITATING", "CEREBRATING", "DELIBERATING", "MUSING", "FROLICKING", "LOLLYGAGGING", "DILLY-DALLYING",
  "BOONDOGGLING", "SHENANIGANING", "RAZZLE-DAZZLING", "CLAUDING", "GITIFYING", "RETICULATING", "HYPERSPACING",
  "QUANTUMIZING", "COMBOBULATING" }

-- One bar item per color.
local function bar()
  local function item(id, text, color) den.ui.status("den-look." .. id, text, { position = "bar", color = color }) end
  item("state", "● " .. label, colors[state])
  item("sep", "\u{e0b1}", colors.dim)
  item("model", "\u{eb08} " .. (model.model or model.provider or "?"), colors.accent)
  item("dot", "·", colors.dim)
  item("level", "\u{f0eb} " .. (model.level or "?"), colors.accent)
end

local function follow(event)
  model = { provider = event.provider, model = event.model, level = event.level }
  bar()
end

-- Host functions are served from session_start on, not while the extension loads.
den.on("session_start", function(event)
  den.ui.style({
    prompt = { background = "#213b49", color = "#dee0e1" },
    code = { border = "rounded", color = "#626875", label = true },
    reply = { time = true },
    tool = { border = "rounded", color = "#d79921" },
    -- The bar shows the model already.
    footer = { model = false, separator = "\u{e0b1}" },
  })
  state, label = "READY", "READY"
  follow(event)
end)
den.on("model", follow)
den.on("before_turn", function()
  state, label = "WORKING", phrases[math.random(#phrases)] .. "..."
  bar()
end)
den.on("stop", function()
  state, label = "READY", "READY"
  bar()
end)
