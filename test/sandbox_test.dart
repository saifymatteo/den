import 'package:test/test.dart';

import 'proc_test.dart' show runTool;
import 'support/harness.dart';

/// Ways around the instruction budget. Each hangs or ends the whole process when it works, so these
/// tests are in a file of their own.
void main() {
  test('a loop in the metatable of the globals cannot run outside the budget', () async {
    final h = Harness.create();
    final ext = h.extension('globals', '''
      den.tool({ name = "globals", run = function() return "fine" end })
      __den_entry = nil
      setmetatable(_G, { __index = function() while true do end end })
    ''');

    expect((await runTool(h, [ext], 'globals'))['content'], 'fine');
  });

  test('no finalizers: Lua runs them without the budget', () async {
    final h = Harness.create();
    final ext = h.extension('gc', '''
      den.tool({ name = "gc", run = function()
        local object = setmetatable({}, { __index = { x = "still works" } })
        local ok, err = pcall(setmetatable, {}, { __gc = function() while true do end end })
        return object.x .. ": " .. tostring(ok) .. " " .. err
      end })
    ''');

    expect((await runTool(h, [ext], 'gc'))['content'], 'still works: false __gc is not available in den');
  });
}
