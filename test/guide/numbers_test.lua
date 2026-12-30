local test = require("den.test")

test("reads its own stream", function() test.equal(test.command("numbers"), "1, 2, 3") end)
