local test = require("den.test")

test("writes a title", function() test.equal(test.command("title", "the end of the day"), "The End Of The Day") end)
