local test = require("den.test")

test("greets", function()
  test.equal(test.command("greet", "Ada"), "Hello, Ada!")
  test.fails(function() test.command("greet") end, "/greet needs <name>: Who to greet")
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

test("keeps friends", function()
  test.command("friends", "add Grace Hopper")
  test.command("friends", "remove Ada")
  test.equal(test.command("friends"), "Grace, Grace Hopper")
  test.fails(function() test.command("friends", "remove Bob") end, "it accepts: Grace, Grace Hopper")
  test.command("friends", "remove all")
  test.equal(test.command("friends"), "")
end)
