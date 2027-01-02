local test = require("den.test")

test("has the defaults", function() test.equal(test.command("alarm"), "bell after 25 minutes") end)

test("leaves out a sound that is off, and takes the minutes of the user", {
  settings = { off = { "bell", "gone" }, minutes = { openai = 5 } },
}, function() test.equal(test.command("alarm"), "horn after 5 minutes") end)

test("takes empty tables", { settings = { off = {}, minutes = {} } },
  function() test.equal(test.command("alarm"), "bell after 0 minutes") end)
