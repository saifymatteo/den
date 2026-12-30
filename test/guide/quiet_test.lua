local test = require("den.test")

test("uses the shared module", function() test.equal(test.command("quiet", "A   B"), "a b") end)
