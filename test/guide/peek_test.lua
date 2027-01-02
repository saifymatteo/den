local test = require("den.test")

-- A WebP image of 30 x 21 pixels in plain ASCII, because test.write takes only text.
local image = "RIFF\x1a\0\0\0WEBPVP8L\x0d\0\0\0/\x1d\0\x05\0(Od\x1d\x03\0\0\0\0"

test("shows an image", { files = { ["a.webp"] = image } }, function()
  test.command("peek", "a.webp")
  local shown = test.messages("shown_image")[1]
  test.contains(shown.path, "a.webp")
  test.equal({ shown.width, shown.height }, { 30, 21 })
end)
