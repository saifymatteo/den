-- den-look: Matteo's pi look on top of the look APIs (ADR 0004): tinted
-- prompt bands, framed code blocks with a language label, tool groups as
-- framed cards, time and duration under each reply, and the `● READY › model · level` status bar.
-- Run den with `--disable den-look` for the plain default look.

local state, model = "READY", {}

local function bar()
  local name = model.model or model.provider or "?"
  den.ui.status("den-look", "● " .. state .. " › " .. name .. " · " .. (model.level or "?"), { position = "bar" })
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
    bar = { color = "#8bd598" },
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
