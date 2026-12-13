import 'dart:async';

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

/// A call to the `read` tool of [path], with id [id].
Map<String, Object?> readCall(String id, String path) => {
  'id': id,
  'name': 'read',
  'input': {'path': path},
};

Future<void> ctrlO(NoctermTester tester) =>
    tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: const ModifierKeys(ctrl: true)));

void main() {
  test('consecutive tool calls show as one closed group line', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
        },
        {
          'tool_calls': [readCall('c3', 'a.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('group', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read them');

      expect(tester.terminalState, containsText('Ran 3 tools'));
      expect(tester.terminalState, isNot(containsText('read {"path"')));
      expect(tester.terminalState, isNot(containsText('alpha')));
      expect(tester.terminalState, containsText('Done.'));
    });
  });
  test('the status line shows the meter before the first turn', () async {
    final core = await Harness.create().core();

    await testNocterm('meter', (tester) async {
      await pumpTui(tester, core);

      expect(tester.terminalState, containsText('0 / 200000 tokens'));
    });
  });
  test('partial output of a running tool shows inside its block', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'bash',
              'input': {'command': r'echo $((40+2)); sleep 1'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('tool output', (tester) async {
      await pumpTui(tester, core);
      final output = core.messages.firstWhere((m) => m['type'] == 'tool_output');
      final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      await tester.enterText('run it');
      await tester.sendEnter();
      await output;
      await tester.pump();

      expect(tester.terminalState, containsText('running…'));
      expect(tester.terminalState, containsText('  42'));
      await done;
    });
  });
  test('a /command sends a command and shows its result', () async {
    final h = Harness.create();
    final ext = h.extension('hello', 'den.command("hello", function(args) return "hello " .. args end)');
    final core = await h.core(extensions: [ext]);

    await testNocterm('command', (tester) async {
      await pumpTui(tester, core);
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/hello world');
      await tester.sendEnter();
      await done;
      await tester.pump();

      expect(tester.terminalState, containsText('hello world'));
      expect(tester.terminalState.findText('hello world'), hasLength(2));
    });
  });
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
  test('a failed call shows its line and first error line in a closed group', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [
            readCall('c1', 'a.txt'),
            {'id': 'c2', 'name': 'nope', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('failed call', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read them');

      expect(tester.terminalState, containsText('Ran 2 tools'));
      final call = tester.terminalState.findText('nope {}').single;
      expect(tester.terminalState.findText('unknown tool "nope"').single.y, call.y + 1);
      expect(tester.terminalState, isNot(containsText('read {"path"')));
    });
  });
  test('a click on the group line opens its calls; a click on a call line opens its output', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('click', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read them');

      final group = tester.terminalState.findText('Ran 2 tools').single;
      await tester.tap(group.x, group.y);
      expect(tester.terminalState.findText('read {"path":"a.txt"}'), hasLength(2));
      expect(tester.terminalState, isNot(containsText('alpha')));

      final call = tester.terminalState.findText('read {"path"').first;
      await tester.tap(call.x, call.y);
      expect(tester.terminalState.findText('alpha'), hasLength(1));
      await tester.tap(call.x, call.y);
      expect(tester.terminalState, isNot(containsText('alpha')));

      await tester.tap(group.x, group.y);
      expect(tester.terminalState, isNot(containsText('read {"path"')));
    });
  });
  test('text between tool calls starts a new group', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
        },
        {
          'text': 'Now the third.',
          'tool_calls': [readCall('c3', 'a.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('two groups', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read them');

      final first = tester.terminalState.findText('Ran 2 tools').single;
      final text = tester.terminalState.findText('Now the third.').single;
      final second = tester.terminalState.findText('Ran 1 tool').single;
      expect(first.y, lessThan(text.y));
      expect(text.y, lessThan(second.y));
    });
  });
  test('ctrl+o opens every group and the full output of every call; again closes them', () async {
    final h = Harness.create()
      ..file('long.txt', [for (var i = 1; i <= 5; i++) 'row $i'].join('\n'))
      ..script([
        {
          'tool_calls': [readCall('c1', 'long.txt')],
        },
        {
          'text': 'Reading.',
          'tool_calls': [readCall('c2', 'long.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('ctrl+o', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read it');
      expect(tester.terminalState, isNot(containsText('row 1')));

      await ctrlO(tester);
      expect(tester.terminalState.findText('read {"path":"long.txt"}'), hasLength(2));
      expect(tester.terminalState.findText('row 5'), hasLength(2));
      // The output sits right under its call.
      final call = tester.terminalState.findText('read {"path"').first;
      expect(tester.terminalState.findText('row 1').first.y, call.y + 1);

      await ctrlO(tester);
      expect(tester.terminalState, isNot(containsText('read {"path"')));
      expect(tester.terminalState, isNot(containsText('row 1')));
      expect(tester.terminalState, containsText('Done.'));
    });
  });
  test('thinking text shows dimmed in its own block, cut until ctrl+o', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('thinking', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      for (var i = 1; i <= 10; i++) {
        messages.add({'type': 'thinking_delta', 'text': 'idea $i${i < 10 ? '\n' : ''}'});
      }
      messages.add({'type': 'text_delta', 'text': 'Answer.'});
      await Future<void>.delayed(Duration.zero);
      await tester.pump();

      expect(tester.terminalState, containsText('thinking'));
      expect(tester.terminalState, containsText('idea 1'));
      expect(tester.terminalState, isNot(containsText('idea 10')));
      expect(tester.terminalState, containsText('more lines'));
      expect(tester.terminalState, containsText('Answer.'));

      await tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: const ModifierKeys(ctrl: true)));
      expect(tester.terminalState, containsText('idea 10'));
    });
  });
}
