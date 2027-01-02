import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'inner_calls_test.dart' show outer, script;
import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, pumpTui, submit;

/// The lines of the screen that have [part], without the spaces and the scroll thumb at the end.
List<String> lines(NoctermTester tester, Pattern part) => [
  for (final line in tester.terminalState.getText().split('\n'))
    if (line.contains(part)) line.replaceFirst(RegExp(r'[ ▐]+$'), ''),
];

/// The lines of calls, by their sign.
List<String> calls(NoctermTester tester) => lines(tester, RegExp('^┃   .*[✓✗…] '));

void main() {
  test('inner calls show under the call that made them, also after a resume', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script(script);
    final ext = h.extension(
      'caller',
      outer('''
      call.run_all({ { name = "read", input = { path = "a.txt" } }, { name = "nope" } })
      return "result of outer"
    '''),
      capabilities: ['tools'],
    );
    final live = await h.core(extensions: [ext]);

    Future<void> check(NoctermTester tester) async {
      // The group counts only the call of the model, and the failed inner call is the business of its caller.
      expect(lines(tester, 'alled 1 tool'), ['┃ ▸ ✓ Called 1 tool  {}']);
      expect(calls(tester), isEmpty);
      await ctrlO(tester);
      expect(calls(tester), ['┃   ▾ ✓ outer {}', '┃     ▾ ✓ read a.txt', '┃       ✗ nope {}']);
      expect(lines(tester, RegExp('alpha|unknown|result of')), [
        '┃       alpha',
        '┃       unknown tool "nope"',
        '┃     result of outer',
      ]);
      // A click on an inner call closes only that one.
      final read = tester.terminalState.findText('read a.txt').single;
      await tester.tap(read.x, read.y);
      expect(tester.terminalState, isNot(containsText('alpha')));
      expect(tester.terminalState, containsText('result of outer'));
    }

    await testNocterm('live', (tester) async {
      await pumpTui(tester, live);
      await submit(tester, live, 'go');
      await check(tester);
    });
    final id = live.log.sessionId;
    await live.close();

    final resumed = await h.core(extensions: [ext], resume: id);
    await testNocterm('resumed', (tester) async {
      await pumpTui(tester, resumed);
      await check(tester);
    });
  });

  test('a closed call shows the inner calls that run', () async {
    final h = Harness.create()..script(script);
    final ext = h.extension(
      'caller',
      '''
      local go = false
      den.tool({ name = "fast", run = function() end })
      den.tool({ name = "slow", run = function() while not go do den.sleep(1) end end })
      den.key("alt+g", function() go = true end)
      ${outer('''
        call.run("fast")
        call.run_all({ { name = "slow", input = { path = "one" } }, { name = "slow", input = { path = "two" } } })
      ''')}
    ''',
      capabilities: ['tools'],
    );
    final core = await h.core(extensions: [ext]);

    await testNocterm('running', (tester) async {
      await pumpTui(tester, core);
      final running = core.messages.firstWhere((m) => m['type'] == 'tool_call' && m['id'] == 'c1.3');
      final done = prompt(core, 'go');
      await running;
      await tester.pump();
      expect(calls(tester), ['┃   ▸ … outer {}', '┃     … slow one', '┃     … slow two']);

      core.send({'type': 'key', 'key': 'alt+g'});
      await done;
      await tester.pump();
      expect(calls(tester), isEmpty);
    });
  });
}
