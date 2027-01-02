-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.
-- relay: the loopback server between one `claude` process and the API (ADR 0003, ported from turn-relay.ts). Each relay
-- owns the state of its running turn. Auth headers pass through in memory and are never logged.
local billing = require("billing")
local claude = require("claude_messages")
local sse = require("den.sse")
local json = den.json
local relays = {}

--- The upstream: https, or http on loopback; no user, password, query or fragment.
function relays.upstream()
  local url = den.env("DEN_CLAUDE_UPSTREAM")
  if not url or url == "" then url = "https://api.anthropic.com" end
  local scheme, authority, rest = url:match("^(%a[%w+.-]*)://([^/?#]*)(.*)$")
  local host = authority and authority:match("^%[([^%]]*)%]") or (authority and authority:match("^([^:]*)"))
  local loopback = host == "127.0.0.1" or host == "::1" or host == "localhost"
  if not scheme or authority == "" or authority:find("@", 1, true) or rest:find("[?#]")
    or not (scheme == "https" or (scheme == "http" and loopback)) then
    error("claude-code: DEN_CLAUDE_UPSTREAM must be https, or http on loopback, without user, password, query or fragment", 0)
  end
  return scheme .. "://" .. authority .. rest:gsub("/+$", "")
end

-- The text of the `error` of an upstream error event.
local function stream_error(err)
  local parts = {}
  if err.type then parts[#parts + 1] = err.type end
  if err.message then parts[#parts + 1] = err.message end
  return #parts > 0 and table.concat(parts, ": ") or "unknown stream error"
end

local stripped_request = { host = true, connection = true, ["content-length"] = true, ["transfer-encoding"] = true,
  ["proxy-authorization"] = true, ["proxy-connection"] = true, ["accept-encoding"] = true }
local stripped_response = { connection = true, ["transfer-encoding"] = true, server = true, date = true,
  ["content-length"] = true }

-- turn-relay.ts: the beta joins Claude Code's own list, once.
local function with_beta(list, beta)
  local seen, merged = {}, {}
  for item in (list or ""):gmatch("[^,]+") do
    local name = item:gsub("^%s+", ""):gsub("%s+$", "")
    if name ~= "" and not seen[name] then seen[name], merged[#merged + 1] = true, name end
  end
  if not seen[beta] then merged[#merged + 1] = beta end
  return table.concat(merged, ",")
end

--- Starts the loopback relay of one worker (turn-relay.ts TurnRelay). It stays up
--- between turns; begin_turn arms it for one turn. Each turn it forwards one
--- POST /v1/messages and streams the reply back.
--- For its worker: url; used: Claude Code sent the request of the turn; rewrite_error: why it could not go out.
function relays.start(upstream)
  local relay = { used = false, denied = 0, active = 0, error_body = "" }
  local function handle(req)
    if req.method ~= "POST" or req.path ~= "/v1/messages" then
      req:respond({ status = 404 })
      return
    end
    if relay.used then
      relay.denied = relay.denied + 1
      req:respond({ status = 400, headers = { ["content-type"] = "application/json" } })
      req:write(json.encode({ type = "error",
        error = { type = "invalid_request_error", message = "DEN_CLAUDE_CODE_TURN_RELAY_CONSUMED" } }))
      return
    end
    relay.used = true
    relay.active = relay.active + 1
    local res
    local ok, err = pcall(function()
      local rewrote, rewritten = pcall(relay.turn.rewrite, req.body)
      if not rewrote then
        relay.rewrite_error = tostring(rewritten)
        req:respond({ status = 502 })
        return
      end
      local headers = {}
      for name, value in pairs(req.headers) do
        if not stripped_request[name] then headers[name] = value end
      end
      headers["accept-encoding"] = "identity"
      if relay.turn.beta then headers["anthropic-beta"] = with_beta(headers["anthropic-beta"], relay.turn.beta) end
      local url = upstream .. "/v1/messages" .. (req.query ~= "" and "?" .. req.query or "")
      res = den.http.open({ method = "POST", url = url, headers = headers, body = rewritten, idle_timeout = 180000 })
      relay.status = res.status
      local out = {}
      for name, value in pairs(res.headers) do
        if not stripped_response[name] then out[name] = value end
      end
      req:respond({ status = res.status, headers = out })
      while true do
        local chunk = res:read()
        if chunk == nil then break end
        relay.turn.on_output()
        if res.status == 200 then
          for _, data in ipairs(relay.read_events(chunk)) do
            if data ~= "[DONE]" then relay.take(json.decode(data)) end
          end
        elseif #relay.error_body < 65536 then
          relay.error_body = (relay.error_body .. chunk):sub(1, 65536)
        end
        req:write(chunk)
      end
    end)
    if res then pcall(res.close, res) end
    if not ok then
      relay.failure = tostring(err):sub(1, 500)
      relay.upstream_failed = relay.status == nil
      if relay.status == nil then pcall(req.respond, req, { status = 502 }) end
    end
    relay.active = relay.active - 1
  end
  -- One event of the reply. A tool input that is not JSON ends the turn.
  function relay.take(event)
    relay.capture.apply(event)
    if relay.capture.bad_input then error(relay.capture.bad_input, 0) end
    relay.turn.on_event(event)
  end
  local server = den.http.serve({ handler = handle })
  relay.url = server.url

  function relay:error_text()
    if self.capture.error then return stream_error(self.capture.error) end
    local ok, payload = pcall(json.decode, self.error_body)
    local message = ok and type(payload) == "table" and type(payload.error) == "table" and payload.error.message
    return type(message) == "string" and message or ""
  end

  -- Arms the relay for one turn (turn-relay.ts beginTurn). `turn` has
  --   rewrite(body): the body to send, or an error; beta: a beta header to add, or nil;
  --   on_event(event): takes each event of the reply; on_output(): runs for each chunk of it.
  function relay:begin_turn(turn)
    self.turn = turn
    self.used, self.denied, self.error_body = false, 0, ""
    self.status, self.failure, self.rewrite_error, self.upstream_failed = nil, nil, nil, nil
    self.read_events, self.capture = sse.reader(), claude.capture()
  end

  -- Ends the turn. Returns the captured reply and the number of requests that it denied, or nil when Claude Code
  -- sent no request. Raises when the reply is not complete.
  function relay:finish()
    -- Let the relay task finish its last read.
    for _ = 1, 500 do
      if self.active == 0 then break end
      den.sleep(10)
    end
    if self.rewrite_error then error("claude-code: " .. self.rewrite_error, 0) end
    if not self.used then return nil end
    local cap = self.capture
    if self.status ~= 200 or not cap.complete then
      local detail = "status " .. tostring(self.status or "unknown") .. ", capture "
        .. (cap.complete and "complete" or "incomplete")
      if self.failure then detail = detail .. ", relay failure " .. self.failure end
      if self.denied > 0 then detail = detail .. ", native retries denied " .. self.denied end
      local said = self:error_text()
      if said ~= "" then
        said = said:sub(1, 500)
        local billed = billing.rejection(said)
        if billed then error(billed, 0) end
        detail = detail .. ", upstream said: " .. said
      end
      if self.status == 200 and not cap.complete and said == "" then
        error("claude-code: upstream stream ended before message_stop (" .. detail .. ")", 0)
      elseif self.status == nil and self.upstream_failed then
        error("claude-code: upstream connection lost before a response (" .. detail .. ")", 0)
      elseif self.status ~= nil and self.status >= 500 then
        error("claude-code: upstream server error (" .. detail .. ")", 0)
      end
      error("claude-code: incomplete upstream response (" .. detail .. ")", 0)
    end
    return cap, self.denied
  end

  function relay:close()
    pcall(server.close, server)
  end
  return relay
end

return relays
