local test = require("den.test")
local paths = require("den.paths")
local null = den.json.null

local function path(...) return table.concat({ ... }, paths.separator) end

test("finds the directories of the user", { env = { HOME = "h" } }, function()
  test.equal({ paths.home(), paths.den(), paths.agents() }, { "h", path("h", ".den"), path("h", ".agents") })
end)

test("on Windows, USERPROFILE is the home", { env = { HOME = null, USERPROFILE = "u" } }, function()
  test.equal({ paths.home(), paths.den(), paths.agents() }, { "u", path("u", ".den"), path("u", ".agents") })
end)

test("without a home there is no directory", { env = { HOME = null, USERPROFILE = null } }, function()
  test.equal(paths.home(), nil)
  test.equal(paths.den(), nil)
  test.equal(paths.agents(), nil)
end)

test("joins parts with one separator, also in a gsub callback", function()
  test.equal(paths.join("a"), "a")
  test.equal(paths.join("a/", "b", "c.md"), path("a", "b", "c.md"))
  test.equal(paths.join("/", "b"), path("", "b"))
  test.equal((("x"):gsub("x", function(x) return paths.join(x, x) end)), path("x", "x"))
end)
