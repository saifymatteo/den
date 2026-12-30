local test = require("den.test")
local text = require("den.text")

-- The characters have 1, 2, 3, 4 and 1 bytes.
local sample = "aé€😀b"

-- What `cut` leaves of the sample for each limit from 0 to `last`.
local function cuts(cut, last)
  local all = {}
  for limit = 0, last do all[#all + 1] = cut(sample, limit) end
  return all
end

test("cuts at a whole character and keeps a complete one at the cut", function()
  test.equal(cuts(text.head, 12),
    { "", "a", "a", "aé", "aé", "aé", "aé€", "aé€", "aé€", "aé€", "aé€😀", sample, sample })
  test.equal(cuts(text.tail, 12),
    { "", "b", "b", "b", "b", "😀b", "😀b", "😀b", "€😀b", "€😀b", "é€😀b", sample, sample })
end)

test("counts characters", function()
  test.equal(cuts(text.chars, 6), { "", "a", "aé", "aé€", "aé€😀", sample, sample })
  test.equal(text.chars("", 3), "")
end)

test("bytes that are no UTF-8 give no error", function()
  local bad = ("\x80"):rep(9)
  test.equal({ #text.head(bad, 1), #text.head(bad, 5), #text.tail(bad, 5), #text.chars(bad, 2) }, { 0, 0, 0, 9 })
end)
