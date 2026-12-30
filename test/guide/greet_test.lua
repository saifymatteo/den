local test = require("den.test")

test("greets", function()
  test.equal(test.command("greet", "Ada"), "Hello, Ada!")
  test.fails(function() test.command("greet") end, "/greet: give a name, as in /greet Ada")
end)

test("reads its settings", { settings = { greeting = "Good day", loud = true } }, function()
  test.equal(test.command("greet", "Ada"), "GOOD DAY, ADA!")
end)

test("puts the date into a prompt", function()
  test.equal(test.command("today"), den.date())
  test.equal(test.event("prompt", { text = "What happened on /today?" }),
    { text = "What happened on " .. den.date() .. "?", notes = { "date of today" }, received = false })
  test.equal(test.event("prompt", { text = "Hi" }), { text = "Hi", notes = {}, received = false })
end)
