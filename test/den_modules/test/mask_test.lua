local test = require("den.test")
local hide = require("den.mask").hide

test("hides each secret everywhere, as plain text; an empty one hides nothing", function()
  test.equal(hide("a.b, a.b and axb; k%1", { "", "a.b", "k%1" }), "[redacted], [redacted] and axb; [redacted]")
  test.equal(hide("plain", {}), "plain")
  test.equal(hide("key=k1", { "k1" }, "[%1]"), "key=[%1]")
end)

test("a secret inside a longer one leaves no part of it, and the list stays as it is", function()
  local secrets = { "abc", "abc-def" }
  test.equal(hide("abc-def abc", secrets), "[redacted] [redacted]")
  test.equal(secrets, { "abc", "abc-def" })
end)

test("a secret that is part of the mark ends", function() test.equal(hide("red", { "red" }), "[redacted]") end)
