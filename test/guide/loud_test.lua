local test = require("den.test")

test("uses the shared module", function() test.equal(test.command("loud", "a   b"), "A B") end)
