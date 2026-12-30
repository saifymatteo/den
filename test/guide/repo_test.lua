local test = require("den.test")

local function git(...)
  local args = { "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ... }
  local _, problem, last = den.proc.spawn({ cmd = "git", args = args }):collect()
  if last.exit ~= 0 then error(problem) end
end

test("streams the last commits", function()
  git("init")
  git("commit", "--allow-empty", "-m", "First")
  git("commit", "--allow-empty", "-m", "Second")
  test.contains(test.tool("git_log").content, "First")
  local result = test.tool("git_log", { count = 1 })
  test.equal(result.is_error, false)
  test.contains(result.content, "Second")
  test.equal(result.content:find("First"), nil)
  test.contains(test.messages("tool_output")[1].text, "Second")
end)

test("shows the branch", function()
  test.equal(test.messages("widget")[1].widget, { title = "Branch", rows = {} })
  git("init")
  git("checkout", "-b", "footer")
  test.event("stop", { text = "Done." })
  test.equal(test.messages("widget")[2].widget.rows, { { mark = "*", color = "info", label = "footer" } })
end)

test("fails outside of a repository", function()
  test.equal(test.tool("git_log").is_error, true)
end)
