-- Bundled `web` extension: the `fetch` and `search` tools, through a 9router server, as in pi.
-- The server: $ROUTER_API_BASE (with its /v1), else `baseUrl` of extensions/9router.json in pi's
-- agent directory. The key: $ROUTER_API_KEY, else the `9router` entry of pi's auth.json. Both
-- variables may stand in ~/.den/.env. Without a server there is no `search`, and `fetch` reads
-- pages directly, as it does when the server fails.

local json = den.json
local TIMEOUT = 30000
-- The most a page may send, and the most a result holds.
local MAX_BODY, MAX_RESULT = 5 * 1024 * 1024, 50 * 1024

local sep = den.platform() == "windows" and "\\" or "/"

local function pi_dir()
  local dir = den.env("PI_CODING_AGENT_DIR")
  if dir and dir ~= "" then return dir end
  local home = den.env("HOME") or den.env("USERPROFILE")
  return home and table.concat({ home, ".pi", "agent" }, sep)
end

-- An object from pi's agent directory; {} when it is missing or broken.
local function pi_file(...)
  local dir = pi_dir()
  if not dir then return {} end
  local path = table.concat({ dir, ... }, sep)
  local ok, value = pcall(function() return json.decode(den.fs.read(path)) end)
  return ok and type(value) == "table" and value or {}
end

local function text_or_nil(value) return type(value) == "string" and value ~= "" and value or nil end

local base = text_or_nil(den.env("ROUTER_API_BASE")) or text_or_nil(pi_file("extensions", "9router.json").baseUrl)
base = base and base:gsub("/+$", "")

-- Read for each call: pi's /login can change it. The order is that of http-providers (ADR 0006).
local function api_key()
  local login = pi_file("auth.json")["9router"]
  if type(login) ~= "table" then login = {} end
  local expired = math.type(login.expires) and login.expires <= den.now()
  return text_or_nil(den.env("ROUTER_API_KEY")) or text_or_nil(login.key)
    or not expired and text_or_nil(login.access) or nil
end

-- `text` without the key: a server may echo it in an error.
local function without_key(text, key)
  local at = 1
  while key do
    local i, j = text:find(key, at, true)
    if not i then break end
    text = text:sub(1, i - 1) .. "[redacted]" .. text:sub(j + 1)
    at = i + 10
  end
  return text
end

-- Sends a request and reads the whole body. Uses den.http.open, which a cancel closes.
local function send(request)
  request.timeout = TIMEOUT
  local response = den.http.open(request)
  local parts, size = {}, 0
  local ok, err = pcall(function()
    while size < MAX_BODY do
      local chunk = response:read()
      if not chunk then break end
      parts[#parts + 1], size = chunk, size + #chunk
    end
  end)
  response:close()
  if not ok then error(err, 0) end
  return response, table.concat(parts)
end

local function router(path, body)
  local headers = { ["content-type"] = "application/json" }
  local key = api_key()
  if key then headers.authorization = "Bearer " .. key end
  local response, text = send({ method = "POST", url = base .. path, headers = headers, body = json.encode(body) })
  if response.status ~= 200 then
    error("status " .. response.status .. ": " .. without_key(text, key):sub(1, 300), 0)
  end
  local ok, value = pcall(json.decode, text)
  if not ok or type(value) ~= "table" then error("the answer is not JSON", 0) end
  return value
end

-- At most `limit` bytes, cut at a whole UTF-8 character.
local function clip(text, limit)
  if #text <= limit then return text end
  return text:sub(1, limit):gsub("[\192-\255][\128-\191]*$", "") .. "\n\n[cut: " .. #text .. " bytes in all]"
end

local ENTITIES = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }

-- The text of an HTML page, one block per line. Not markdown, but readable without the server.
local function page_text(html)
  for _, tag in ipairs({ "script", "style", "head", "svg" }) do
    local any_case = tag:gsub("%a", function(c) return "[" .. c .. c:upper() .. "]" end)
    html = html:gsub("<" .. any_case .. "[%s>].-</" .. any_case .. "%s*>", " ")
  end
  html = html:gsub("<!%-%-.-%-%->", " "):gsub("%s+", " ")
  html = html:gsub("<(/?)(%w+)[^>]*>", function(close, tag)
    tag = tag:lower()
    if tag == "br" or tag == "p" or tag == "div" or tag == "tr" or tag == "pre" or tag:match("^h%d$") then return "\n" end
    if tag == "li" and close == "" then return "\n- " end
    return ""
  end)
  html = html:gsub("<[^>]*>", "")
  html = html:gsub("&#(%d+);", function(n)
    local ok, char = pcall(utf8.char, tonumber(n))
    return ok and char or nil
  end):gsub("&(%w+);", ENTITIES)
  return (html:gsub("[ \t]*\n[ \t]*", "\n"):gsub("\n\n+", "\n\n"):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function fetch_direct(url, format)
  local response, body = send({ url = url, headers = { accept = "text/html, text/*, application/json" } })
  if response.status >= 400 then error("status " .. response.status, 0) end
  local html = (response.headers["content-type"] or ""):find("html", 1, true)
  return html and format ~= "html" and page_text(body) or body
end

local function fetch_router(url, format, limit)
  local page = router("/web/fetch", { model = "exa", url = url, format = format, max_characters = limit })
  local text = type(page.content) == "table" and page.content.text or page.content
  if type(text) ~= "string" then error("the answer has no text", 0) end
  local title = text_or_nil(page.title)
  return title and "# " .. title .. "\n\n" .. text or text
end

den.tool({
  name = "fetch",
  description = "Read a web page. Returns markdown by default.",
  parameters = {
    type = "object",
    properties = {
      url = { type = "string", description = "http or https URL" },
      format = { type = "string", enum = { "markdown", "text", "html" }, description = "Default markdown" },
      max_characters = { type = "integer", description = "Most characters to return (default 10000, at most "
        .. MAX_RESULT .. ")" },
    },
    required = { "url" },
  },
  run = function(input)
    local url, format = input.url, input.format or "markdown"
    if type(url) ~= "string" or not url:match("^https?://") then error("fetch: url must be an http(s) URL", 0) end
    local limit = math.min(input.max_characters or 10000, MAX_RESULT)
    if limit < 1 then limit = MAX_RESULT end

    local note = ""
    if base then
      local ok, text = pcall(fetch_router, url, format, limit)
      if ok then return clip(text, limit) end
      note = "[the fetch server failed: " .. tostring(text) .. "; read directly]\n\n"
    end
    local ok, text = pcall(fetch_direct, url, format)
    if not ok then error(note .. "fetch: " .. tostring(text), 0) end
    return note .. clip(text, limit)
  end,
})

if not base then return end

local function result_lines(i, result)
  local url = text_or_nil(result.url)
  local lines = { i .. ". " .. (text_or_nil(result.title) or url or "(no title)") }
  if url then lines[#lines + 1] = "   " .. url end
  if text_or_nil(result.published_at) then lines[#lines + 1] = "   " .. result.published_at:sub(1, 10) end
  if text_or_nil(result.snippet) then
    lines[#lines + 1] = "   " .. clip(result.snippet:gsub("%s+", " "), 300):gsub("\n\n%[cut.*$", "…")
  end
  return table.concat(lines, "\n")
end

den.tool({
  name = "search",
  description = "Search the web or the news. Returns title, URL and snippet of each result.",
  parameters = {
    type = "object",
    properties = {
      query = { type = "string" },
      search_type = { type = "string", enum = { "web", "news" }, description = "Default web" },
      max_results = { type = "integer", description = "1 to 10 (default 5)" },
    },
    required = { "query" },
  },
  run = function(input)
    if type(input.query) ~= "string" or input.query == "" then error("search: query is required", 0) end
    local ok, answer = pcall(router, "/search", { model = "exa", query = input.query,
      search_type = input.search_type or "web", max_results = math.max(1, math.min(input.max_results or 5, 10)) })
    if not ok then error("search: " .. tostring(answer), 0) end
    local results = type(answer.results) == "table" and answer.results or {}
    if #results == 0 then return "No results." end
    local out = {}
    for i, result in ipairs(results) do out[i] = result_lines(i, result) end
    return clip(table.concat(out, "\n\n"), MAX_RESULT)
  end,
})
