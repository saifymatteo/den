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

  // After the budget is spent, each of these gives Lua a function that it once called with the hooks off.
  for (final (name, code) in [
    ('the handler of xpcall', 'xpcall(loop, loop)'),
    ('the handler of an error that is no budget error', 'xpcall(error, loop, "first")'),
    ('a handler that fails itself', 'xpcall(loop, function() error("again") end)'),
    ('an xpcall in a handler', 'xpcall(loop, function() xpcall(loop, loop) end)'),
    ('a pattern in xpcall', 'xpcall(string.find, loop, ("a"):rep(300000), "a.-b")'),
    ('__close in xpcall', 'xpcall(function() local open <close> = closing; loop() end, loop)'),
    ('__close at the end of coroutine.wrap', 'coroutine.wrap(function() local open <close> = closing; loop() end)()'),
    (
      '__close in coroutine.close',
      '''
        local co = coroutine.create(function() local open <close> = closing; loop() end)
        coroutine.resume(co)
        coroutine.close(co)
      ''',
    ),
    (
      'coroutine.close after a new budget',
      '''
        local co = coroutine.create(function() local open <close> = closing; loop() end)
        coroutine.resume(co)
        coroutine.yield('{"op":"sleep","args":{"ms":1}}')
        coroutine.close(co)
      ''',
    ),
    ('a comparator of table.sort', 'xpcall(table.sort, loop, { 3, 2, 1 }, loop)'),
    ('a callback of gsub', 'xpcall(string.gsub, loop, "abc", ".", loop)'),
  ]) {
    test('a loop has the budget: $name', () async {
      final h = Harness.create();
      final ext = h.extension('handler', '''
        local function loop() while true do end end
        local closing = setmetatable({}, { __close = loop })
        den.tool({ name = "handler", run = function()
          pcall(function() $code end)
          for _ = 1, 2000 do end
          return "not stopped"
        end })
      ''');

      expect((await runTool(h, [ext], 'handler'))['content'], contains('instruction budget exceeded'));
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  test('xpcall keeps its results, its arguments, its handler and yields', () async {
    final h = Harness.create();
    final ext = h.extension('xpcall', '''
      den.tool({ name = "xpcall", run = function()
        local function handler(problem) return "handled " .. tostring(problem) end
        local function work(a, b) den.sleep(1); return b, a end
        local function fail(text) den.sleep(1); error(text, 0) end
        local good = table.pack(xpcall(work, handler, 1, nil))
        local bad = table.pack(xpcall(fail, handler, "late"))
        local inner = table.pack(xpcall(function() return pcall(error, "inner") end, handler))
        return den.json.encode({ good.n, good[1], good[3], bad.n, bad[1], bad[2], inner[2], inner[3] })
      end })
    ''');

    expect((await runTool(h, [ext], 'xpcall'))['content'], '[3,true,1,2,false,"handled late",false,"inner"]');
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
