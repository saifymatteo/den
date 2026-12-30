local test = require("den.test")
local paths = require("den.paths")
local null = den.json.null

local function path(...) return table.concat({ ... }, paths.separator) end

test("finds the directories of the user", { env = { HOME = "h" } }, function()
  test.equal({ paths.home(), paths.den(), paths.pi() }, { "h", path("h", ".den"), path("h", ".pi", "agent") })
end)

test("on Windows, USERPROFILE is the home; an empty variable counts as not set",
  { env = { HOME = null, USERPROFILE = "u", PI_CODING_AGENT_DIR = "" } }, function()
    test.equal({ paths.home(), paths.den(), paths.pi() }, { "u", path("u", ".den"), path("u", ".pi", "agent") })
  end)

test("PI_CODING_AGENT_DIR replaces the directory of pi", { env = { HOME = "h", PI_CODING_AGENT_DIR = "p" } }, function()
  test.equal(paths.pi(), "p")
end)

test("without a home there is no directory", { env = { HOME = null, USERPROFILE = null } }, function()
  test.equal(paths.home(), nil)
  test.equal(paths.den(), nil)
  test.equal(paths.pi(), nil)
end)

test("joins parts with one separator, also in a gsub callback", function()
  test.equal(paths.join("a"), "a")
  test.equal(paths.join("a/", "b", "c.md"), path("a", "b", "c.md"))
  test.equal(paths.join("/", "b"), path("", "b"))
  test.equal((("x"):gsub("x", function(x) return paths.join(x, x) end)), path("x", "x"))
end)
