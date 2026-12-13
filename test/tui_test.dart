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

KeyboardEvent ctrl(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(ctrl: true));

Future<void> pumpTui(NoctermTester tester, Core core) =>
    tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info));

void main() {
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
  test('ctrl+j and shift+enter add a new line; the input grows and the prompt keeps the lines', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Got it.'},
      ]);
    final core = await h.core();
    final sent = <Map<String, Object?>>[];

    await testNocterm('multi-line', (tester) async {
      await tester.pumpComponent(
        DenTui(
          messages: core.messages,
          send: (m) {
            sent.add(m);
            core.send(m);
          },
          info: core.info,
        ),
      );
      await tester.enterText('line one');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyJ));
      await tester.enterText('line two');
      await tester.sendKeyEvent(
        KeyboardEvent(logicalKey: LogicalKey.enter, modifiers: const ModifierKeys(shift: true)),
      );
      await tester.enterText('line three');

      final one = tester.terminalState.findText('line one').single;
      expect(tester.terminalState.findText('line two').single.y, one.y + 1);

      await submit(tester, core, '');
      expect(sent.single, {'type': 'prompt', 'text': 'line one\nline two\nline three'});
    });
  });
  test('ctrl+c clears the input; a second ctrl+c in a row exits', () async {
    final core = await Harness.create().core();
    var quits = 0;

    await testNocterm('ctrl+c', (tester) async {
      await tester.pumpComponent(
        DenTui(messages: core.messages, send: core.send, info: core.info, onQuit: () => quits++),
      );
      await tester.enterText('draft');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));

      expect(tester.terminalState, isNot(containsText('draft')));
      expect(quits, 0);

      await tester.enterText('x');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expect(quits, 0, reason: 'a key between the two ctrl+c starts again');

      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expect(quits, 1);
    });
  });
  test('ctrl+d exits only when the input is empty', () async {
    final core = await Harness.create().core();
    var quits = 0;

    await testNocterm('ctrl+d', (tester) async {
      await tester.pumpComponent(
        DenTui(messages: core.messages, send: core.send, info: core.info, onQuit: () => quits++),
      );
      await tester.enterText('draft');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
      expect(quits, 0);

      for (var i = 0; i < 5; i++) {
        await tester.sendBackspace();
      }
      await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
      expect(quits, 1);
    });
  });
  test('the placeholder shows the idle text after turn_end (#23)', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hello from echo.'},
      ]);
    final core = await h.core();

    await testNocterm('placeholder', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'hi there');

      expect(tester.terminalState, isNot(containsText('working')));
      expect(tester.terminalState, containsText('prompt, or /command'));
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
