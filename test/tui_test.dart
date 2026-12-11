import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Starts the TUI on [core], types [text] and presses Enter, then waits for
/// the end of the turn and renders it.
Future<void> submit(NoctermTester tester, Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  await tester.enterText(text);
  await tester.sendEnter();
  await done;
  await tester.pump();
}

Future<void> pumpTui(NoctermTester tester, Core core) =>
    tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info));

void main() {
  test('a prompt streams the reply into the transcript', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hello from echo.'},
      ]);
    final core = await h.core();

    await testNocterm('prompt', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'hi there');

      expect(tester.terminalState, containsText('hi there'));
      expect(tester.terminalState, containsText('Hello from echo.'));
    });
  });
  test('a tool call and its result show as one block; a long result is cut until ctrl+o', () async {
    final h = Harness.create()
      ..file('long.txt', [for (var i = 1; i <= 10; i++) 'row $i'].join('\n'))
      ..script([
        {
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'long.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('tool block', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read it');

      final screen = tester.terminalState.getText();
      expect(screen, contains('read {"path":"long.txt"}'));
      expect(screen, contains('row 1'));
      expect(screen, isNot(contains('row 10')));
      expect(screen, contains('more lines'));
      // The result sits right under its call.
      final call = tester.terminalState.findText('read {"path"').single;
      expect(tester.terminalState.findText('row 1').first.y, call.y + 1);

      await tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: const ModifierKeys(ctrl: true)));
      expect(tester.terminalState, containsText('row 10'));
      expect(tester.terminalState, containsText('Done.'));
    });
  });
}
