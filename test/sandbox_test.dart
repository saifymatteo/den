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

  // The prelude looks pcall up when a task starts. This one leaves a variable to close on a dead task.
  String openTask({required String work, required String close}) =>
      '''
      den.tool({ name = "open", run = function() end })
      local real = pcall
      den.on("tool_call", function()
        pcall = function()
          pcall = real
          local open <close> = setmetatable({}, { __close = function() $close end })
          $work
        end
      end)
    ''';

  Future<Map> open({required String work, required String close}) {
    final h = Harness.create();
    return runTool(h, [h.extension('open', openTask(work: work, close: close))], 'open');
  }

  test('an error in __close on a dead task is contained', () async {
    final result = await open(work: 'local first; first.field = 1', close: 'error("again")');
    expect(result['is_error'], isTrue);
    expect(result['content'], contains("local 'first'"));
  });

  test('a loop in __close on a dead task has the budget', () async {
    expect((await open(work: 'local first; first.field = 1', close: 'while true do end'))['is_error'], isTrue);
  });

  test('a loop in __close cannot run once the budget is spent', () async {
    final result = await open(work: 'while true do end', close: 'while true do end');
    expect(result['content'], contains('instruction budget exceeded'));
  });

  for (final call in [
    'string.find(text, "a.-b")',
    'text:gsub("a*a*b", "")',
    'text:match("%b()")',
    'text:gmatch("[ab]-c")()',
  ]) {
    test('a pattern that backtracks has the budget: $call', () async {
      final h = Harness.create();
      final ext = h.extension('pattern', '''
        den.tool({ name = "pattern", run = function()
          local text = ("${call.contains('%b') ? '(' : 'a'}"):rep(300000)
          pcall(function() $call end)
          return "not stopped"
        end })
      ''');

      expect((await runTool(h, [ext], 'pattern'))['content'], contains('instruction budget exceeded'));
    }, timeout: const Timeout(Duration(seconds: 20)));
  }
}
