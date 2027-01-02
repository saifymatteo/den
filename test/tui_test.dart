import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/link.dart';
import 'package:den/src/tui/markdown.dart';
import 'package:den/src/tui/table.dart' show columnWidths;
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart'
    show ClipboardManager, Color, FontStyle, FontWeight, ListView, NoctermBinding, Size, TextStyle;
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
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

Future<void> pumpTui(NoctermTester tester, Core core, {PromptHistory? history, String? home}) => tester.pumpComponent(
  DenTui(messages: core.messages, send: core.send, info: core.info, history: history, home: home),
);

/// The text of the input line.
String inputLine(NoctermTester tester) {
  // The input sits right above the last rule, which has the footer under it.
  final lines = tester.terminalState.getText().split('\n');
  return lines[lines.lastIndexWhere((l) => l.startsWith('─')) - 1].trim();
}

/// A call to the `read` tool of [path], with id [id].
Map<String, Object?> readCall(String id, String path) => {
  'id': id,
  'name': 'read',
  'input': {'path': path},
};

Future<void> ctrlO(NoctermTester tester) =>
    tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: const ModifierKeys(ctrl: true)));

const reply =
    '## Plan\n\nThis is **bold** and *italic*. See [docs](https://example.com).\n\n- first\n- second\n\n```dart\nprint(42);\n```\n';

final palette = builtInThemes[defaultTheme]!;

/// The rule above the input at the start of a turn: a word and the time.
final working = matches(RegExp(r'━ [A-Z][a-z]+ · 0s ━━'));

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

      expect(tester.terminalState, containsText('Read 3 files'));
      expect(tester.terminalState, isNot(containsText('✓ read')));
      expect(tester.terminalState, isNot(containsText('alpha')));
      expect(tester.terminalState, containsText('Done.'));
    });
  });
  test('a turn that an extension starts shows the label of its prompt', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Answer.'},
      ]);
    final ask = h.extension(
      'ask',
      'den.command("ask", function() den.prompt("a long text", { label = "/ask dart" }) end)',
      capabilities: ['prompt'],
    );
    final core = await h.core(extensions: [ask]);

    await testNocterm('label', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, '/ask');

      expect(tester.terminalState.findText('/ask'), hasLength(1), reason: 'the label, not the command too');
      expect(tester.terminalState, containsText('/ask dart'));
      expect(tester.terminalState, isNot(containsText('a long text')));
      expect(tester.terminalState, containsText('Answer.'));
      expect(tester.terminalState, isNot(containsText('Working')));
    });
  });
  group('what is no prompt of the user', () {
    Future<StreamController<Map<String, Object?>>> pump(
      NoctermTester tester, {
      void Function(Map<String, Object?> message)? onSend,
    }) async {
      final core = await Harness.create().core();
      final messages = StreamController<Map<String, Object?>>.broadcast();
      await tester.pumpComponent(DenTui(messages: messages.stream, send: onSend ?? (_) {}, info: core.info));
      return messages;
    }

    Future<void> send(
      NoctermTester tester,
      StreamController<Map<String, Object?>> messages,
      Map<String, Object?> message,
    ) async {
      messages.add(message);
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
    }

    test('a skill shows as a closed block of its own, next to what the user typed', () async {
      await testNocterm('skill', (tester) async {
        final messages = await pump(tester);
        await send(tester, messages, {
          'type': 'prompt',
          'from': 'skills',
          'text': '<skill>Ask me.</skill> the plan',
          'label': '/skill:grill the plan',
          'notes': ['skill grill'],
          'request': 'the plan',
        });
        expect(tester.terminalState, containsText('┃ ▸ skill grill'));
        expect(tester.terminalState, containsText('┃ the plan'));
        expect(tester.terminalState, isNot(containsText('Ask me.')));
        // Each has a band in colors of its own.
        TextStyle style(String text) {
          final at = tester.terminalState.findText(text).single;
          return tester.terminalState.getCellAt(at.x, at.y)!.style;
        }

        expect(style('the plan').backgroundColor, palette.promptBackground);
        expect(style('skill grill').backgroundColor, palette.extensionBackground);
        expect(style('skill grill').color, isNot(style('the plan').color));
        final at = tester.terminalState.findText('skill grill').single;
        await tester.tap(at.x, at.y);
        expect(tester.terminalState, containsText('Ask me.'));
      });
    });

    test('a skill inside a prompt shows under it, without the typed text', () async {
      await testNocterm('inline', (tester) async {
        final messages = await pump(tester);
        await tester.enterText('look, /skill:grill');
        await tester.sendEnter();
        await send(tester, messages, {
          'type': 'prompt',
          'text': 'look, /skill:grill\n\nAsk me.',
          'label': 'look, /skill:grill',
          'notes': ['skill grill'],
          'steered': false,
        });
        await ctrlO(tester);
        expect(tester.terminalState.findText('look, /skill:grill'), hasLength(1));
        expect(tester.terminalState, containsText('▾ skill grill'));
        expect(tester.terminalState, containsText('Ask me.'));
      });
    });

    test('a message that an extension received takes the place of the prompt', () async {
      await testNocterm('received', (tester) async {
        final messages = await pump(tester);
        await tester.enterText('[wire] Look here.');
        await tester.sendEnter();
        expect(tester.terminalState, containsText('┃ [wire]'));
        await send(tester, messages, {
          'type': 'prompt',
          'text': 'Message from t7. Look here.',
          'label': '[wire] Look here.',
          'from': 'herdr',
          'received': true,
          'notes': ['message from t7'],
          'steered': false,
        });
        expect(tester.terminalState, containsText('▸ message from t7'));
        expect(tester.terminalState, isNot(containsText('[wire]')));
      });
    });

    test('results of commands are hints: one replaces the last, but the list of another command stays', () async {
      await testNocterm('hints', (tester) async {
        final messages = await pump(tester);
        Future<void> end(String name, String text) =>
            send(tester, messages, {'type': 'command_end', 'name': name, 'text': text});
        await end('reload', 'Reloaded 16 extensions.');
        await end('reload', 'Reloaded 17 extensions.');
        expect(tester.terminalState, isNot(containsText('Reloaded 16')));
        final at = tester.terminalState.findText('Reloaded 17 extensions.').single;
        expect(at.x, 1, reason: 'no sign before it');
        expect(tester.terminalState.getText().split('\n')[at.y + 1].trim(), '', reason: 'off the rule');
        expect(tester.terminalState.getCellAt(at.x, at.y)!.style.color, palette.dim);

        await end('jobs', 'job 1\njob 2');
        expect(tester.terminalState, isNot(containsText('Reloaded')));
        final lines = tester.terminalState.getText().split('\n').map((l) => l.trimRight()).toList();
        final list = lines.indexOf(' job 1');
        expect(lines.sublist(list - 1, list + 2), [' /jobs', ' job 1', ' job 2'], reason: 'the command names the list');
        await end('reload', 'Reloaded 17 extensions.');
        expect(tester.terminalState, containsText('job 2'));
      });
    });

    test('a prompt during a turn waits above the input until the agent gets it', () async {
      await testNocterm('queue', (tester) async {
        final messages = await pump(tester);
        Future<void> type(String text) async {
          await tester.enterText(text);
          await tester.sendEnter();
        }

        await type('first');
        expect(tester.terminalState, containsText('┃ first'));
        await send(tester, messages, {'type': 'prompt', 'text': 'first', 'steered': false});
        await type('second');
        await type('/jobs');
        await type('third');
        // Each title shows once, over all that waits for the same.
        final lines = [for (final line in tester.terminalState.getText().split('\n')) line.trim()];
        final top = lines.indexWhere((line) => line.startsWith('queued'));
        expect(lines.sublist(top, top + 5), [
          'queued, after this step · alt+up to edit the last prompt',
          'second',
          'queued, after this turn',
          '/jobs',
          'third',
        ]);
        expect(tester.terminalState, isNot(containsText('┃ second')));

        await send(tester, messages, {'type': 'prompt', 'text': 'second', 'steered': true});
        expect(tester.terminalState, containsText('┃ second'));
        expect(tester.terminalState, isNot(containsText('after this step')));
        await send(tester, messages, {'type': 'turn_end', 'text': ''});
        await send(tester, messages, {'type': 'command_end', 'name': 'jobs', 'text': 'no background jobs'});
        await send(tester, messages, {'type': 'prompt', 'text': 'third', 'steered': false});
        expect(tester.terminalState, containsText('┃ third'));
        expect(tester.terminalState, isNot(containsText('queued')));
        expect(tester.terminalState.findText('┃ first'), hasLength(1));
      });
    });

    for (final (name, shown) in [('compact', 'Compacting the context'), ('reload', 'Reloading the extensions')]) {
      test('a queued /$name leaves the queue when it starts, and its text shows; the next one still waits', () async {
        await testNocterm('queued command', (tester) async {
          final messages = await pump(tester);
          for (final text in ['first', '/$name', '/$name']) {
            await tester.enterText(text);
            await tester.sendEnter();
          }
          await send(tester, messages, {'type': 'prompt', 'text': 'first', 'steered': false});
          int waiting() => tester.terminalState.findText('   /$name').length;

          // den does it by itself inside the turn: the commands of the user still wait.
          await send(tester, messages, {'type': 'work', 'kind': name});
          expect(waiting(), 2);
          await send(tester, messages, {'type': 'work'});
          await send(tester, messages, {'type': 'turn_end', 'text': 'One.'});

          await send(tester, messages, {'type': 'work', 'kind': name});
          expect(tester.terminalState, containsText(' $shown ━━'));
          expect(waiting(), 1);
          await send(tester, messages, {'type': 'work'});
          await send(tester, messages, {'type': 'command_end', 'name': name, 'text': null});
          expect(waiting(), 1);
          await send(tester, messages, {'type': 'work', 'kind': name});
          expect(tester.terminalState, isNot(containsText('queued')));
        });
      });
    }

    test('Alt+Up takes the last queued prompt back into the input, above what is there', () async {
      await testNocterm('take back', (tester) async {
        final sent = <Map<String, Object?>>[];
        final messages = await pump(tester, onSend: sent.add);
        Future<void> altUp() => tester.sendKeyEvent(
          KeyboardEvent(logicalKey: LogicalKey.arrowUp, modifiers: const ModifierKeys(alt: true)),
        );
        for (final text in ['first', 'second', 'third']) {
          await tester.enterText(text);
          await tester.sendEnter();
        }
        await send(tester, messages, {'type': 'prompt', 'text': 'first', 'steered': false});

        await altUp();
        expect(sent.last, {'type': 'take_back'});
        await send(tester, messages, {'type': 'taken_back', 'text': 'third'});
        expect(inputLine(tester), 'third');
        expect(tester.terminalState.findText('third'), hasLength(1));
        expect(tester.terminalState, containsText('queued, after this step'));

        await altUp();
        await send(tester, messages, {'type': 'taken_back', 'text': 'second'});
        expect(tester.terminalState, isNot(containsText('queued')));
        await tester.sendEnter();
        expect(sent.last, {'type': 'prompt', 'text': 'second\n\nthird'});

        await send(tester, messages, {'type': 'prompt', 'text': 'second\n\nthird', 'steered': true});
        final before = sent.length;
        await altUp();
        expect(sent, hasLength(before), reason: 'nothing waits');
      });
    });

    test('a prompt without a provider does not stay in the queue', () async {
      final core = await Harness.create().core(provider: null, interactive: true);
      await testNocterm('none', (tester) async {
        await pumpTui(tester, core);
        await submit(tester, core, 'one');
        await submit(tester, core, 'two');
        expect(tester.terminalState, containsText('┃ two'));
        expect(tester.terminalState, isNot(containsText('queued')));
      });
    });
  });
  test('the input sits between two rules, above one line of items, which starts with the place', () async {
    final h = Harness.create();
    Directory('${h.workDir}/.git').createSync();
    h.file('.git/HEAD', 'ref: refs/heads/main\n');
    final core = await h.core();

    await testNocterm('look', (tester) async {
      await pumpTui(tester, core, home: h.root.path);

      final lines = tester.terminalState.getText().split('\n');
      final input = lines.lastIndexWhere((l) => l.startsWith('─')) - 1;
      expect(lines[input].trim(), '', reason: 'no prompt sign, no placeholder (#68)');
      expect(lines[input - 1].trim(), matches(RegExp(r'^━+$')));
      expect(lines[input + 1].trim(), matches(RegExp(r'^─+$')));
      expect(lines[input + 2], matches(RegExp(r'^ work · main  +echo • medium   ctx +0%   ▾ $')));
      expect(lines, hasLength(input + 3));
      expect(lines.join(), isNot(contains(core.log.sessionId)));
    });
  });
  test('the footer shows no branch outside git, and the model when one is set', () async {
    final h = Harness.create();
    final core = await Core.start(
      CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'echo', model: 'echo-1', env: h.env),
    );
    addTearDown(core.close);

    await testNocterm('no git', (tester) async {
      await pumpTui(tester, core);

      final screen = tester.terminalState.getText();
      expect(screen.split('\n').last, matches(RegExp(r'^ work  +echo-1 • medium   ctx +0%   ▾ $')));
    });
  });
  test('the sidebar shortens a Windows home, and only a whole directory name', () async {
    final core = await Harness.create().core();
    final info = {...core.info, 'cwd': r'C:\Users\me\den', 'branch': 'main'};

    await testNocterm('windows', size: const Size(120, 24), (tester) async {
      Future<void> pump(String home) =>
          tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: info, home: home));
      await pump(r'C:\Users\me');
      expect(tester.terminalState, containsText(r' ~\den '));
      await pump(r'C:\Users\m');
      expect(tester.terminalState, containsText(r' C:\Users\me\den '));
    });
  });
  test('a new session message updates the footer', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('footer', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      messages.add({...core.info, 'cwd': '/new/place', 'branch': 'feature', 'model': 'other-model'});
      await Future<void>.delayed(Duration.zero);
      await tester.pump();

      expect(tester.terminalState, containsText(' place · feature'));
      expect(tester.terminalState, containsText('other-model'));
    });
  });
  test('/name shows the session name in the sidebar', () async {
    final h = Harness.create();
    final core = await h.core();

    await testNocterm('name', size: const Size(130, 24), (tester) async {
      await pumpTui(tester, core, home: h.root.path);
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/name fix the footer');
      await tester.sendEnter();
      await done;
      await tester.pump();

      expect(tester.terminalState.getText().split('\n').first, contains('│ fix the footer '));
    });
  });
  test('a start on an old session shows its history, also when its only turn failed', () async {
    final h = Harness.create();
    final ext = h.extension('down', '''
      den.provider({ name = "down", context_window = 1000, stream = function() error("no login", 0) end })
    ''');
    final first = await h.core(provider: 'down', extensions: [ext]);
    final end = first.messages.firstWhere((m) => m['type'] == 'turn_end');
    first.send({'type': 'prompt', 'text': 'my long prompt'});
    await end;
    await first.close();

    final core = await h.core(provider: null, resume: first.log.sessionId, extensions: [ext]);

    await testNocterm('history', (tester) async {
      await pumpTui(tester, core);

      expect(tester.terminalState, containsText('┃ my long prompt'));
      expect(tester.terminalState, containsText('no login'));
    });
  });
  test('a text that an extension gives inside a turn shows with its label, also after a restart', () async {
    final h = Harness.create(context: false)
      ..script([
        {'text': 'Done.'},
      ]);
    final steer = h.extension('steer', '''
      den.on("before_reply", function() return { message = "Wrap up now.", label = "nearly full" } end)
    ''');
    final first = await h.core(extensions: [steer]);
    await testNocterm('steered', (tester) async {
      await pumpTui(tester, first);
      await prompt(first, 'go');
      await tester.pump();

      expect(tester.terminalState, containsText('▸ nearly full'));
      await ctrlO(tester);
      expect(tester.terminalState, containsText('Wrap up now.'));
    });

    await first.close();
    final again = await h.core(resume: first.log.sessionId);
    await testNocterm('steered before', (tester) async {
      await pumpTui(tester, again);

      expect(tester.terminalState, containsText('▸ nearly full'));
    });
  });
  test('a tool call cut by a crash shows as interrupted, not as running', () async {
    final core = await Harness.create().core();
    final info = {
      ...core.info,
      'transcript': [
        {
          'type': 'assistant',
          'data': {'text': ''},
        },
        {'type': 'tool_call', 'data': readCall('c1', 'a.txt')},
      ],
    };

    await testNocterm('interrupted', (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: info));

      expect(tester.terminalState, containsText('✗ read a.txt'));
      expect(tester.terminalState, containsText('interrupted'));
      expect(tester.terminalState, isNot(containsText('running…')));
    });
  });
  test('a resumed named session shows its name in the sidebar', () async {
    final h = Harness.create();
    final first = await h.core();
    final done = first.messages.firstWhere((m) => m['type'] == 'command_end');
    first.send({'type': 'command', 'name': 'name', 'args': 'old work'});
    await done;
    await first.close();
    final core = await h.core(resume: first.log.sessionId);

    await testNocterm('resume name', size: const Size(130, 24), (tester) async {
      await pumpTui(tester, core, home: h.root.path);

      expect(tester.terminalState, containsText('│ old work'));
    });
  });
  test('Shift+Tab cycles the thinking level and the footer shows it', () async {
    final h = Harness.create();
    final core = await h.core();

    await testNocterm('level', (tester) async {
      await pumpTui(tester, core);
      String footer() => tester.terminalState.getText().split('\n').last.trimRight();
      Future<void> shiftTab() async {
        final told = core.messages.firstWhere((m) => m['type'] == 'model');
        await tester.sendKeyEvent(
          KeyboardEvent(logicalKey: LogicalKey.tab, modifiers: const ModifierKeys(shift: true)),
        );
        await told;
        await tester.pump();
      }

      expect(footer(), contains(' echo • medium '));
      await shiftTab();
      expect(footer(), contains(' echo • high '));
      await shiftTab();
      await shiftTab();
      expect(footer(), contains(' echo • off '));
      expect(core.info['level'], 'off');
    });
  });
  test('Shift+Tab cycles the levels of the session message', () async {
    final core = await Harness.create().core();
    expect(core.info['levels'], ['off', 'minimal', 'low', 'medium', 'high', 'xhigh']);
    final sent = <Map<String, Object?>>[];
    final info = {
      ...core.info,
      'levels': ['medium', 'deep'],
    };

    await testNocterm('levels', (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: sent.add, info: info));
      await tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.tab, modifiers: const ModifierKeys(shift: true)));

      expect(sent, [
        {'type': 'level', 'level': 'deep'},
      ]);
    });
  });
  test('extension status items show in the footer', () async {
    final h = Harness.create();
    final ext = h.extension('memo', 'den.on("session_start", function() den.ui.status("memo", "3 memories") end)');
    final core = await h.core(extensions: [ext]);

    await testNocterm('status', (tester) async {
      await pumpTui(tester, core);

      final footer = tester.terminalState.getText().split('\n').last;
      expect(footer, contains('3 memories'));
    });
  });
  test('a long status leaves room for the place and the model', () async {
    final h = Harness.create();
    final ext = h.extension('look', '''
      den.on("session_start", function()
        den.ui.status("usage", string.rep("long ", 30), { position = "right" })
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    await testNocterm('long status', (tester) async {
      await pumpTui(tester, core);
      expect(tester.terminalState, containsText(' work'));
      expect(tester.terminalState, containsText('echo • medium'));
    });
  });
  test('the status items at the left come before those at the right; one without a position is left', () async {
    final h = Harness.create();
    final ext = h.extension('look', '''
      den.on("session_start", function()
        den.ui.status("usage", "5h 45%", { position = "right" })
        den.ui.status("memo", "3 memories")
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    await testNocterm('positions', (tester) async {
      await pumpTui(tester, core);

      final lines = tester.terminalState.getText().split('\n');
      expect(lines.last, matches(RegExp(r'^ work  +echo • medium   ctx +0%   3 memories   5h 45%   ▾ $')));
    });
  });
  test('a scroll up shows a jump label; Ctrl+End, a click or a prompt goes back to the end (#70)', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('jump', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      Future<void> stream(String text) async {
        messages.add({'type': 'text_delta', 'text': text});
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
        await tester.pump();
      }

      Future<void> up() async {
        await tester.sendKeyEvent(KeyboardEvent(logicalKey: LogicalKey.pageUp));
        await tester.pump();
      }

      final label = containsText('↓ Jump to latest message · ctrl+end');
      for (var i = 0; i < 60; i++) {
        await stream('line $i\n\n');
      }
      expect(tester.terminalState, containsText('line 59'), reason: 'the view follows the output');
      expect(tester.terminalState, isNot(label));

      await up();
      expect(tester.terminalState, label);
      await stream('newest\n\n');
      expect(tester.terminalState, isNot(containsText('newest')), reason: 'the view stays');

      await tester.sendKeyEvent(ctrl(LogicalKey.end));
      await tester.pump();
      expect(tester.terminalState, containsText('newest'));
      expect(tester.terminalState, isNot(label));

      await up();
      final at = tester.terminalState.findText('↓ Jump to latest').single;
      await tester.tap(at.x, at.y);
      await tester.pump();
      expect(tester.terminalState, isNot(label));

      await up();
      await tester.enterText('my prompt');
      await tester.sendEnter();
      await tester.pump();
      await tester.pump();
      expect(tester.terminalState, containsText('┃ my prompt'));
      expect(tester.terminalState, isNot(label));
    });
  });
  test('a thumb at the right shows how much there is, only when not all fits', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('thumb', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      List<int> thumb() => [
        for (final (y, line) in tester.terminalState.getText().split('\n').indexed)
          if (line.endsWith('▐')) y,
      ];
      Future<void> stream(int lines) async {
        messages.add({'type': 'text_delta', 'text': 'line\n\n' * lines});
        for (var i = 0; i < 3; i++) {
          await tester.pump();
        }
      }

      await stream(3);
      expect(thumb(), <int>[]);
      await stream(20);
      final end = thumb();
      expect(end, isNot(<int>[]));
      expect(end.first, greaterThan(0), reason: 'at the end of the content');
      await stream(60);
      expect(thumb().length, lessThan(end.length), reason: 'more content, a smaller thumb');
      for (var i = 0; i < 20; i++) {
        await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.pageUp));
      }
      await tester.pump();
      expect(thumb().first, 0);
    });
  });
  test('the context meter is a bar that changes color at 50% and 70% (#67)', () async {
    final sizes = {
      950: '950', 8000: '8k', 8622: '8.6k', 9960: '10k', 159000: '159k', 200000: '200k', //
      999999: '1M', 1000000: '1M', 1048576: '1M', 1500000: '1.5M',
    };
    expect({for (final tokens in sizes.keys) tokens: formatTokens(tokens)}, sizes);
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('meter', (tester) async {
      final info = {...core.info, 'motion': 'off'};
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: info));
      for (final (used, bar, color) in [
        (25, '██       25%', palette.info),
        (50, '████     50%', palette.warning),
        (75, '██████   75%', palette.bad),
      ]) {
        messages.add({'type': 'meter', 'used': used, 'limit': 100});
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
        final at = tester.terminalState.findText(bar).single;
        expect(tester.terminalState.getCellAt(at.x, at.y)!.style.color, color);
      }
    });
  });
  test('a status item keeps the color its extension gives; a bad color is an error (#66)', () async {
    final h = Harness.create();
    final ext = h.extension('look', '''
      den.on("session_start", function()
        den.ui.status("ready", "● READY", { color = "#5489a4" })
        den.ui.status("usage", "5h 80%", { position = "right", color = "#cd9a22" })
        local ok, err = pcall(den.ui.status, "bad", "x", { color = "red" })
        den.ui.status("err", tostring(err))
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    expect(core.info['status_colors'], {'ready': '#5489a4', 'usage': '#cd9a22'});
    expect((core.info['status'] as Map)['err'], contains('color must be a #rrggbb color'));

    await testNocterm('colors', (tester) async {
      await pumpTui(tester, core);
      final ready = tester.terminalState.findText('● READY').single;
      expect(tester.terminalState.getCellAt(ready.x, ready.y)!.style.color, const Color(0x5489a4));
    });
  });
  test('a status item changes its text and leaves when removed', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('look', '''
      den.on("session_start", function() den.ui.status("usage", "5h 45%") end)
      den.on("before_turn", function()
        den.ui.status("usage", "5h 46%", { position = "right" })
        den.ui.status("gone", "x")
        den.ui.status("gone", nil)
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    await testNocterm('move', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'hello');

      final lines = tester.terminalState.getText().split('\n');
      final input = lines.lastIndexWhere((l) => l.startsWith('─')) - 1;
      expect(lines[input - 1], endsWith(' ✓ done · 0s ━━'));
      expect(lines.last, endsWith('   5h 46%   ▾ '));
      expect(tester.terminalState.getText(), isNot(contains('gone')));
    });
  });
  test('a click on a call that runs shows its whole line, also without output', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('long call', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      messages.add({
        'type': 'tool_call',
        'id': 'c1',
        'name': 'bash',
        'input': {'command': 'sleep 1 ${'word ' * 20}end'},
      });
      await tester.pump();
      expect(tester.terminalState, isNot(containsText('word end')));
      final at = tester.terminalState.findText('bash \$ sleep').single;
      await tester.tap(at.x, at.y);
      await tester.pump();
      expect(tester.terminalState, containsText('word end'));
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
  test('a /command shows its result and not itself, as in pi', () async {
    final h = Harness.create();
    final ext = h.extension(
      'hello',
      'den.command("hello", function(args) return "hi " .. args end, { argument = { name = "who", description = "Whom to greet" } })',
    );
    final core = await h.core(extensions: [ext]);

    await testNocterm('command', (tester) async {
      await pumpTui(tester, core);
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/hello world');
      await tester.sendEnter();
      await done;
      await tester.pump();

      expect(tester.terminalState, containsText('hi world'));
      expect(tester.terminalState, isNot(containsText('/hello')));
    });
  });
  test('/compact shows a spinner while it runs, then that it is done', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    // Holds the compaction, so the test sees it run.
    final slow = h.extension('slow', 'den.on("compact", function() den.sleep(300) end)');
    final core = await h.core(extensions: [slow]);

    await testNocterm('compact', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'first');
      await submit(tester, core, 'second');
      final runs = core.messages.firstWhere((m) => m['type'] == 'work');
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/compact');
      await tester.sendEnter();
      await runs;
      await tester.pump();
      expect(tester.terminalState, containsText('Compacting the context'));
      expect(tester.terminalState, isNot(containsText('/compact')));

      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('▸ Compacted the context: '));
      expect(tester.terminalState, containsText('A summary replaces 1 prompt and 0 tool calls.'));
      expect(tester.terminalState, isNot(containsText('Compacting')));

      expect(tester.terminalState, isNot(containsText('Summary of 3 messages.')));
      await ctrlO(tester);
      // The view follows the end one frame after a block above it opened.
      await tester.pump();
      expect(tester.terminalState, containsText('Summary of 3 messages.'));
    });
  });
  test('a key of an extension inserts text at the cursor, also during a turn; keys of den stay', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': 'b1',
              'name': 'bash',
              'input': {'command': 'sleep 0.5'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final mark = h.extension('mark', r"""
      den.key("alt+m", function() den.ui.insert("[mark] ") end)
      den.key("ctrl+u", function() den.ui.insert("taken") end)
    """);
    final core = await h.core(extensions: [mark]);

    await testNocterm('key', (tester) async {
      await pumpTui(tester, core);
      final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
      await tester.enterText('go');
      await tester.sendEnter();
      await running;
      await tester.enterText('ab');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.arrowLeft));
      final inserted = core.messages.firstWhere((m) => m['type'] == 'insert');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyM, modifiers: ModifierKeys(alt: true)));
      await inserted;
      await tester.pump();
      expect(inputLine(tester), 'a[mark] b');

      await tester.sendKeyEvent(ctrl(LogicalKey.keyU));
      await tester.pump();
      expect(inputLine(tester), 'b');
      await done;
    });
  });
  test('den.key refuses a key that would take typed text', () async {
    final h = Harness.create();

    final (code, _, err) = await h.cli([
      '--provider',
      'echo',
      '-e',
      h.extension('k', 'den.key("v", print)'),
      '-p',
      'x',
    ]);

    expect(code, 1);
    expect(err, contains('"v" is no key'));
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

      expect(tester.terminalState, containsText('Read 1 file, called 1 tool'));
      final call = tester.terminalState.findText('nope {}').single;
      expect(tester.terminalState.findText('unknown tool "nope"').single.y, call.y + 1);
      expect(tester.terminalState, isNot(containsText('✓ read')));
    });
  });
  test('a group line counts its calls by kind, as pi-compact-tools does (#63)', () {
    expect(groupSummary(['read', 'read', 'grep', 'bash']), 'Read 2 files, searched 1 pattern, ran 1 command');
    expect(groupSummary(['edit', 'write', 'nope', 'other']), 'Edited 1 file, wrote 1 file, called 2 tools');
    expect(callArgument('bash', {'command': 'ls\nwc -l'}), r'$ ls');
    expect(callArgument('read', {'path': 'a.txt'}), 'a.txt');
    expect(callArgument('nope', <String, Object?>{}), '{}');
  });
  test('a call that reads a skill has a block of its own, between the groups of other calls', () async {
    final h = Harness.create();
    Directory('${h.workDir}/skills/tdd').createSync(recursive: true);
    h
      ..file('a.txt', 'alpha')
      ..file('skills/tdd/SKILL.md', 'Red, then green.')
      ..script([
        {
          'tool_calls': [
            readCall('c1', 'a.txt'),
            readCall('c2', 'skills/tdd/SKILL.md'),
            readCall('c3', 'a.txt'),
            readCall('c4', 'a.txt'),
            readCall('c5', 'skills/gone/SKILL.md'),
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();
    await testNocterm('skill', size: const Size(80, 40), (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'test it');
      final state = tester.terminalState;
      final lines = state.getText().split('\n');
      int row(String text) => state.findText(text).single.y;
      final (before, skill, after) = (row('Read 1 file'), row('skill tdd'), row('Read 2 files'));
      expect([before, skill, after], orderedEquals([before, skill, after]..sort()));
      expect(lines[skill].trimRight(), '┃ ▸ ✓ skill tdd');
      expect(state.getCellAt(0, skill)!.style.color, palette.extension);
      expect(state.getCellAt(78, skill)!.style.backgroundColor, palette.extensionBackground);
      expect(lines[row('skill gone')], startsWith('┃ ✗ skill gone'));
      expect(state.getCellAt(0, row('skill gone'))!.style.color, palette.bad);
      await ctrlO(tester);
      expect(tester.terminalState, containsText('Red, then green.'));
    });
  });
  test('only a read of a SKILL.md in a directory counts as a skill', () {
    expect(skillOf('read', {'path': '/home/me/.agents/skills/tdd/SKILL.md'}), 'tdd');
    expect(skillOf('read', {'path': r'C:\me\skills\tdd\SKILL.md'}), 'tdd');
    expect(skillOf('read', {'path': '/skills/tdd/tests.md'}), isNull);
    expect(skillOf('read', {'path': 'SKILL.md'}), isNull);
    expect(skillOf('edit', {'path': '/skills/tdd/SKILL.md'}), isNull);
    expect(skillOf('read', null), isNull);
  });
  test('a tool group is a band of its own; its bar and sign tell whether a call failed', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt')],
        },
        {'text': 'Good.'},
        {
          'tool_calls': [readCall('c2', 'gone.txt')],
        },
        {'text': 'Bad.'},
      ]);
    final core = await h.core();
    await testNocterm('band', size: const Size(80, 40), (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read it');
      await submit(tester, core, 'read the other');
      final state = tester.terminalState;
      final lines = state.getText().split('\n');
      final [good, bad] = [for (final at in state.findText('Read 1 file')) at.y];
      expect(lines[good], startsWith('┃ ▸ ✓ Read 1 file  a.txt'));
      expect(lines[bad], startsWith('┃ ✗ Read 1 file'));
      expect(lines[bad + 1], startsWith('┃   ✗ read gone.txt'));
      // A blank row above and below, as around a prompt.
      expect([lines[good - 1].trimRight(), lines[good + 1].trimRight()], ['┃', '┃']);
      expect(state.getCellAt(0, good)!.style.color, palette.good);
      expect(state.getCellAt(0, bad)!.style.color, palette.bad);
      expect(state.getCellAt(78, good)!.style.backgroundColor, palette.toolBackground);
      expect(state.getCellAt(1, state.findText('Good.').single.y)!.style.backgroundColor, isNull);
    });
  });
  test('only what hides something has a fold sign, and a click elsewhere changes nothing', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('signs', size: const Size(80, 40), (tester) async {
      // The block of what loaded can have a sign of its own.
      final info = {...core.info, 'loaded': null};
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: info));
      Future<String> screenAfter(List<Map<String, Object?>> all) async {
        all.forEach(messages.add);
        await tester.pump();
        return tester.terminalState.getText();
      }

      Map<String, Object?> result(String id, String text, {bool error = false}) => {
        'type': 'tool_result',
        'id': id,
        'content': text,
        'is_error': error,
      };

      // One line of error: all of it shows already.
      var screen = await screenAfter([
        {'type': 'tool_call', ...readCall('c1', 'one.txt')},
        result('c1', 'gone', error: true),
      ]);
      expect(screen, isNot(contains('▸')));
      final at = tester.terminalState.findText('Read 1 file').single;
      await tester.tap(at.x, at.y);
      expect(tester.terminalState, isNot(containsText('┃ ▾')));

      // A longer error hides lines, and a call that is done hides itself.
      screen = await screenAfter([
        {'type': 'tool_call', ...readCall('c2', 'two.txt')},
        result('c2', 'gone\nfor good', error: true),
      ]);
      expect(screen, contains('  ▸ ✗ read two.txt'));
      expect(screen, contains('┃ ✗ Read 2 files'));
      screen = await screenAfter([
        {'type': 'tool_call', ...readCall('c3', 'three.txt')},
        result('c3', ''),
      ]);
      expect(screen, contains('┃ ▸ ✗ Read 3 files'));
      await ctrlO(tester);
      // No output: the open group shows the call without a sign.
      expect(tester.terminalState, containsText('┃     ✓ read three.txt'));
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

      final group = tester.terminalState.findText('Read 2 files').single;
      await tester.tap(group.x, group.y);
      expect(tester.terminalState.findText('read a.txt'), hasLength(2));
      expect(tester.terminalState, isNot(containsText('alpha')));

      final call = tester.terminalState.findText('read a.txt').first;
      await tester.tap(call.x, call.y);
      expect(tester.terminalState.findText('alpha'), hasLength(1));
      await tester.tap(call.x, call.y);
      expect(tester.terminalState, isNot(containsText('alpha')));

      await tester.tap(group.x, group.y);
      expect(tester.terminalState, isNot(containsText('✓ read')));
    });
  });
  test('a click right of the text or on the output counts too', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha\nbeta')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('click area', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read them');
      const right = 70;

      final group = tester.terminalState.findText('Read 2 files').single;
      await tester.tap(right, group.y);
      expect(tester.terminalState.findText('read a.txt'), hasLength(2));

      await tester.tap(right, tester.terminalState.findText('read a.txt').first.y);
      expect(tester.terminalState.findText('beta'), hasLength(1));
      expect(tester.terminalState.findText('read a.txt'), hasLength(2), reason: 'the group stays open');

      final output = tester.terminalState.findText('beta').single;
      await tester.tap(output.x, output.y);
      expect(tester.terminalState, isNot(containsText('beta')));
      expect(tester.terminalState.findText('read a.txt'), hasLength(2));

      await tester.tap(right, group.y);
      expect(tester.terminalState, isNot(containsText('read a.txt')));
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

      final first = tester.terminalState.findText('Read 2 files').single;
      final text = tester.terminalState.findText('Now the third.').single;
      final second = tester.terminalState.findText('Read 1 file').single;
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

    await testNocterm('ctrl+o', size: const Size(80, 40), (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read it');
      expect(tester.terminalState, isNot(containsText('row 1')));

      await ctrlO(tester);
      expect(tester.terminalState.findText('read long.txt'), hasLength(2));
      expect(tester.terminalState.findText('row 5'), hasLength(2));
      // The output sits right under its call.
      final call = tester.terminalState.findText('read long.txt').first;
      expect(tester.terminalState.findText('row 1').first.y, call.y + 1);

      await ctrlO(tester);
      expect(tester.terminalState, isNot(containsText('✓ read')));
      expect(tester.terminalState, isNot(containsText('row 1')));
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
  group('the rule above the input', () {
    /// The color of each column of the rule.
    List<Color?> colors(NoctermTester tester) {
      final y = tester.terminalState.getText().split('\n').indexWhere((l) => l.startsWith('━'));
      return [for (var x = 0; x < 80; x++) tester.terminalState.getCellAt(x, y)!.style.color];
    }

    Future<void> withTurn(
      String motion,
      Future<void> Function(NoctermTester tester, Future<void> Function(Map<String, Object?>) receive) body, {
      DateTime Function() now = DateTime.now,
    }) async {
      final info = {...(await Harness.create().core()).info, 'motion': motion};
      final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
      addTearDown(messages.close);
      await testNocterm('rule', (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: info, now: now));
        await tester.enterText('hi');
        await tester.sendEnter();
        await body(tester, (m) async {
          messages.add(m);
          await tester.pump();
        });
      });
    }

    Future<void> wait(NoctermTester tester, int milliseconds) async {
      await Future<void>.delayed(Duration(milliseconds: milliseconds));
      await tester.pump();
    }

    test('a light runs along it without a rebuild of the transcript', () async {
      await withTurn('full', (tester, receive) async {
        final (first, transcript) = (colors(tester), tester.findComponent<ListView>());
        await wait(tester, 300);
        expect(colors(tester), isNot(first));
        expect(tester.findComponent<ListView>(), same(transcript));
      });
    });

    test('with the motion off it has one color', () async {
      await withTurn('off', (tester, receive) async {
        expect(colors(tester).toSet(), {palette.accent});
        await wait(tester, 300);
        expect(colors(tester).toSet(), {palette.accent});
      });
    });

    for (final motion in ['full', 'off']) {
      test('it shows a word that changes every few seconds, and the time, with the motion $motion', () async {
        final start = DateTime(2027);
        var now = start;
        await withTurn(motion, now: () => now, (tester, receive) async {
          await receive({'type': 'prompt', 'text': 'hi'});
          await receive({
            'type': 'tool_call',
            'id': '1',
            'name': 'bash',
            'input': {'command': 'dart test'},
          });
          // The word of each second.
          final words = <String>[];
          for (var second = 0; second < 60; second++) {
            now = start.add(Duration(seconds: second));
            await receive({'type': 'tool_output', 'id': '1', 'text': '.'});
            final shown = RegExp('━ ([A-Z][a-z]+) · ${second}s ━━').firstMatch(tester.terminalState.getText());
            expect(shown, isNotNull, reason: 'no word and time at $second s, or the rule names the tool');
            words.add(shown![1]!);
          }
          final changes = [
            for (var i = 1; i < words.length; i++)
              if (words[i] != words[i - 1]) i,
          ];
          expect(changes.length, inInclusiveRange(6, 30));
          for (var i = 1; i < changes.length; i++) {
            expect(changes[i] - changes[i - 1], changes.first, reason: 'never the same word twice in a row');
          }
        });
      });
    }

    test('it tells how the turn ended, and how long it took', () async {
      var now = DateTime(2027);
      await withTurn('full', now: () => now, (tester, receive) async {
        await receive({'type': 'prompt', 'text': 'hi'});
        now = now.add(const Duration(seconds: 14));
        await receive({'type': 'turn_end', 'text': 'Good.'});
        expect(tester.terminalState, containsText(' ✓ done · 14s ━━'));

        await receive({'type': 'prompt', 'text': 'again'});
        await receive({'type': 'turn_end', 'text': null});
        expect(tester.terminalState, containsText(' ✗ stopped · 0s ━━'));

        // Esc: the core reports it, then sends the part of the reply that arrived.
        await receive({'type': 'prompt', 'text': 'more'});
        await receive({'type': 'text_delta', 'text': 'Par'});
        await receive({'type': 'error', 'message': 'cancelled'});
        await receive({'type': 'turn_end', 'text': 'Par'});
        expect(tester.terminalState, containsText(' ✗ stopped · 0s ━━'));
        await receive({'type': 'prompt', 'text': 'last'});
        await receive({'type': 'turn_end', 'text': 'Good.'});
        expect(tester.terminalState, containsText(' ✓ done · 0s ━━'));
      });
    });

    test('work that the conversation does not show has its own text, also inside a turn', () async {
      await withTurn('full', (tester, receive) async {
        const texts = {
          'compact': 'Compacting the context',
          'reload': 'Reloading the extensions',
          'summary': 'Summarizing the branch',
        };
        // den compacts by itself before a reply.
        await receive({'type': 'prompt', 'text': 'hi'});
        await receive({'type': 'work', 'kind': 'compact'});
        expect(tester.terminalState, containsText(' Compacting the context ━━'));
        await receive({'type': 'work'});
        expect(tester.terminalState.getText(), contains(RegExp(r'━ [A-Z][a-z]+ · 0s ━━')));

        await receive({'type': 'turn_end', 'text': 'Good.'});
        for (final MapEntry(key: kind, value: text) in texts.entries) {
          await receive({'type': 'work', 'kind': kind});
          expect(tester.terminalState, containsText(' $text ━━'));
          await receive({'type': 'work'});
          expect(tester.terminalState, containsText(' ✓ done · 0s ━━'));
        }
      });
    });

    test('it flashes after a turn, then comes to rest', () async {
      await withTurn('full', (tester, receive) async {
        await receive({'type': 'prompt', 'text': 'hi'});
        await receive({'type': 'turn_end', 'text': 'Good.'});
        expect(colors(tester).first, palette.good);
        // Whether a timer asked for another frame.
        Future<bool> asked() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          return NoctermBinding.instance.buildOwner.hasDirtyElements;
        }

        expect(await asked(), isTrue);
        await wait(tester, 2100);
        expect(colors(tester).first, palette.dim);
        expect(await asked(), isFalse);
      });
    });
  });
  test('new output does not parse the replies before it again', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();
    await testNocterm('cache', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      Future<void> send(Map<String, Object?> message) async {
        messages.add(message);
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
      }

      await send({'type': 'text_delta', 'text': 'One '});
      await send({'type': 'text_delta', 'text': '**two**'});
      expect(tester.terminalState, containsText('One two'));
      final reply = tester.findComponent<Markdown>();
      await send({'type': 'tool_call', 'id': 'c1', 'name': 'bash', 'input': <String, Object?>{}});
      await send({'type': 'tool_output', 'id': 'c1', 'text': 'line'});
      expect(tester.terminalState, containsText('line'));
      expect(tester.findComponent<Markdown>(), same(reply));

      await send({
        'type': 'style',
        'style': {
          'code': {'border': 'rounded'},
        },
      });
      expect(tester.findComponent<Markdown>(), isNot(same(reply)), reason: 'a new style renders again');
    });
  });
  group('copy', () {
    /// Shows [text] as a reply and drags from [from] to the end of [to].
    Future<void> drag(NoctermTester tester, String text, String from, String to, {Object? style}) async {
      final core = await Harness.create().core();
      final messages = StreamController<Map<String, Object?>>.broadcast();
      final info = {...core.info, 'style': style};
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: info));
      messages.add({'type': 'text_delta', 'text': text});
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
      final start = tester.terminalState.findText(from).first;
      final end = tester.terminalState.findText(to).first;
      await tester.mouseMove(start.x, start.y, end.x + to.length, end.y);
      await tester.pump();
    }

    setUp(() => ClipboardManager.copy('before'));

    test('a drag over the transcript copies the text, with its blank lines', () async {
      await testNocterm('drag', (tester) async {
        await drag(tester, 'First one.\n\nSecond **bold** one.', 'one.', 'bold');
        expect(ClipboardManager.paste(), 'one.\n\nSecond bold');
      });
    });
    test('a long line that wraps is copied as one line', () async {
      final line = [for (var i = 10; i < 50; i++) 'word$i'].join(' ');
      await testNocterm('wrap', (tester) async {
        await drag(tester, line, 'word10', 'word49');
        expect(ClipboardManager.paste(), line);
      });
    });
    test('a list keeps its bullets', () async {
      await testNocterm('list', (tester) async {
        await drag(tester, '- first\n- second', '- first', 'second');
        expect(ClipboardManager.paste(), '- first\n- second');
      });
    });
    test('a drag over a code block copies the code, without the line above it', () async {
      await testNocterm('code', (tester) async {
        await drag(tester, 'Run:\n\n```sh\ncd den\n  dart test\n```', 'cd den', 'dart test');
        expect(ClipboardManager.paste(), 'cd den\n  dart test');
        final from = tester.terminalState.findText('Run:').single;
        final to = tester.terminalState.findText('cd den').single;
        await tester.mouseMove(from.x, from.y, to.x + 6, to.y);
        expect(ClipboardManager.paste(), 'Run:\n\n\ncd den');
      });
    });
    test('a drag over a table copies the cells, without the grid and the buttons', () async {
      await testNocterm('table', (tester) async {
        await drag(tester, '| ab | cd |\n|---|---|\n| ef | gh |\n\nEnd.', 'ab', 'End.');
        expect(ClipboardManager.paste(), matches(RegExp(r'^ab cd\s+ef gh\s+End\.$')));
      });
    });
    test('a double click copies the word; a path is one word; two slow clicks copy nothing', () async {
      await testNocterm('word', (tester) async {
        await drag(tester, 'Open lib/src/tui.dart, then stop.', 'Open', 'Open');
        Future<void> click() async {
          final at = tester.terminalState.findText('src').single;
          await tester.tap(at.x, at.y);
        }

        ClipboardManager.copy('before');
        await click();
        await Future<void>.delayed(const Duration(milliseconds: 450));
        await click();
        expect(ClipboardManager.paste(), 'before');
        await click();
        expect(ClipboardManager.paste(), 'lib/src/tui.dart');
      });
    });
    test('a drag from a double click selects by word, forward and backward', () async {
      await testNocterm('words', (tester) async {
        await drag(tester, 'alpha beta gamma\n\ndelta epsilon zeta', 'alpha', 'alpha');
        Future<void> wordDrag(String from, String to) async {
          final a = tester.terminalState.findText(from).single;
          final b = tester.terminalState.findText(to).single;
          await tester.tap(a.x + 2, a.y);
          await tester.mouseMove(a.x + 2, a.y, b.x + 2, b.y);
        }

        await wordDrag('beta', 'gamma');
        expect(ClipboardManager.paste(), 'beta gamma');
        await wordDrag('beta', 'epsilon');
        expect(ClipboardManager.paste(), 'beta gamma\n\ndelta epsilon');
        await wordDrag('epsilon', 'beta');
        expect(ClipboardManager.paste(), 'beta gamma\n\ndelta epsilon');
      });
    });
    test('new output during a drag keeps the selection', () async {
      final core = await Harness.create().core();
      final messages = StreamController<Map<String, Object?>>.broadcast();
      await testNocterm('stream', (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
        Future<void> stream(String text) async {
          messages.add({'type': 'text_delta', 'text': text});
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
          await tester.pump();
        }

        for (var i = 10; i < 50; i++) {
          await stream('line $i\n\n');
        }
        final at = tester.terminalState.findText('line 45').single;
        await tester.press(at.x, at.y);
        await tester.press(at.x + 7, at.y);
        await stream('line 50\n\nline 51\n\n');
        final end = tester.terminalState.findText('line 47').single;
        await tester.press(end.x + 7, end.y);
        await tester.release(end.x + 7, end.y);
        expect(ClipboardManager.paste(), 'line 45\n\nline 46\n\nline 47');
      });
    });
    test('Copied shows after a copy and goes away', () async {
      await testNocterm('label', (tester) async {
        await drag(tester, 'Some text.', 'Some', 'text');
        expect(tester.terminalState, containsText(' Copied '));
        await Future<void>.delayed(const Duration(milliseconds: 2100));
        await tester.pump();
        expect(tester.terminalState, isNot(containsText('Copied')));
      });
    });
    test('the footer copies too; a new selection clears the old one', () async {
      final h = Harness.create();
      final ext = h.extension('items', '''
        den.on("session_start", function()
          den.ui.status("memory", "Memory ready")
        end)
      ''');
      final core = await h.core(extensions: [ext]);
      await testNocterm('status', (tester) async {
        await pumpTui(tester, core);
        Color? background(String text) {
          final at = tester.terminalState.findText(text).first;
          return tester.terminalState.getCellAt(at.x, at.y)!.style.backgroundColor;
        }

        final plain = background('Memory');
        for (final text in ['Memory ready', 'medium', 'work']) {
          final at = tester.terminalState.findText(text).first;
          await tester.mouseMove(at.x, at.y, at.x + text.length, at.y);
          await tester.pump();
          expect(ClipboardManager.paste(), text);
          if (text == 'Memory ready') expect(background('Memory'), isNot(plain));
        }
        expect(background('Memory'), plain);
      });
    });
    group('buttons', () {
      /// Clicks [button] in the row of the text [label], checks what it copied, and that it says so in its place.
      Future<void> copies(NoctermTester tester, String label, String button, String copied) async {
        final row = tester.terminalState.findText(label).single.y;
        final at = tester.terminalState.findText('\u00a0$button\u00a0').singleWhere((at) => at.y == row);
        await tester.tap(at.x + 1, at.y);
        expect(ClipboardManager.paste(), copied);
        await tester.pump();
        // The sign takes the place of the label, so nothing moves.
        final width = button.length + 2;
        final done = tester.terminalState.getTextAt(at.x, row, length: width);
        expect(done!.replaceAll('\u00a0', ' '), matches(RegExp(r'^ +✓( copied)? +$')));
      }

      test('a code block and a table have them in the line above, without a hover', () async {
        await testNocterm('blocks', (tester) async {
          await drag(
            tester,
            'Some text.\n\n```sh\nls -l\n\npwd\n```\n| a | b |\n|---|---|\n| 1,5 | x |',
            'Some',
            'Some',
          );
          await copies(tester, '\u00a0sh\u00a0', 'copy code', 'ls -l\n\npwd');
          await copies(tester, 'CSV', 'copy table', '| a | b |\n|---|---|\n| 1,5 | x |');
          await copies(tester, 'CSV', 'CSV', 'a,b\n"1,5",x');
        });
        await testNocterm('tsv', (tester) async {
          await drag(tester, '| a | b |\n|---|---|\n| 1,5 | x |', '1,5', '1,5');
          await copies(tester, 'CSV', 'TSV', 'a\tb\n1,5\tx');
        });
      });
    });
    group('cells', () {
      Future<void> hover(NoctermTester tester, String text) async {
        final at = tester.terminalState.findText(text).first;
        await tester.hover(at.x, at.y);
      }

      Future<void> copies(NoctermTester tester, String button, String copied) async {
        final at = tester.terminalState.findText('\u00a0$button\u00a0').single;
        await tester.tap(at.x + 1, at.y);
        expect(ClipboardManager.paste(), copied);
      }

      /// The rows with a copy button.
      List<String> lines(NoctermTester tester) => [
        for (final line in tester.terminalState.getText().split('\n'))
          if (line.contains('copy')) line.replaceAll('\u00a0', ' ').trim(),
      ];

      test('the mouse on a block of a reply shows the buttons in the blank row above it', () async {
        await testNocterm('reply', (tester) async {
          const text = 'Some **bold** text.\n\n- one\n\n  more\n- two';
          await drag(tester, text, 'Some', 'Some');
          await tester.hover(0, 20);
          final before = tester.terminalState.getText().split('\n');
          expect(lines(tester), <String>[]);
          await hover(tester, 'bold');
          expect(lines(tester), ['── copy text  copy reply ──']);
          final row = tester.terminalState.findText('copy').first.y;
          expect(row, tester.terminalState.findText('bold').single.y - 1);
          expect(before[row].trim(), '', reason: 'it covers no text');

          await copies(tester, 'copy text', 'Some **bold** text.');
          await hover(tester, 'two');
          expect(lines(tester), ['── copy list  copy reply ──'], reason: 'only those of one block');
          await copies(tester, 'copy reply', text);
          await hover(tester, 'two');
          await copies(tester, 'copy list', '- one\n\n  more\n- two');
          await tester.hover(0, 20);
          expect(lines(tester), <String>[]);
        });
      });

      test('a list with a code block has two lines, and each label says what it copies', () async {
        await testNocterm('nested', (tester) async {
          await drag(tester, '1. Build:\n   ```sh\n   dart build\n   ```', 'Build', 'Build');
          await hover(tester, 'dart build');
          expect(lines(tester), ['── copy list ──', matches(RegExp(r'^── sh ─+ copy code ──$'))]);
        });
      });

      test('a reply of only code blocks offers the whole reply too', () async {
        await testNocterm('only code', (tester) async {
          const text = '```sh\nls\n```\n\n```sh\npwd\n```';
          await drag(tester, text, 'ls', 'ls');
          await hover(tester, 'pwd');
          expect(lines(tester), [endsWith(' copy code ──'), '── copy reply ──', endsWith(' copy code ──')]);
          await copies(tester, 'copy reply', text);
        });
      });

      test('a prompt, a message of an extension and tool calls copy; a click on a button folds nothing', () async {
        final core = await Harness.create().core();
        final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
        await testNocterm('bands', size: const Size(80, 40), (tester) async {
          await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
          for (final m in [
            {
              'type': 'prompt',
              'text': 'my prompt\n\nAsk me.',
              'label': 'my prompt',
              'notes': ['skill grill'],
            },
            {'type': 'tool_call', ...readCall('c1', 'a.txt')},
            {'type': 'tool_result', 'id': 'c1', 'content': 'alpha'},
            {'type': 'tool_call', ...readCall('c2', 'b.txt')},
            {'type': 'tool_result', 'id': 'c2', 'content': 'beta'},
          ]) {
            messages.add(m);
          }
          await tester.pump();

          await hover(tester, 'skill grill');
          await copies(tester, 'copy text', 'Ask me.');
          expect(tester.terminalState, isNot(containsText('Ask me.')), reason: 'still closed');
          await hover(tester, 'Read 2 files');
          await copies(tester, 'all output', '# read\nalpha\n\n# read\nbeta');
          expect(tester.terminalState, isNot(containsText('read b.txt')), reason: 'still closed');

          final group = tester.terminalState.findText('Read 2 files').single;
          await tester.tap(group.x, group.y);
          await hover(tester, 'read b.txt');
          expect(lines(tester), [endsWith('── copy output  copy input ──')], reason: 'not those of the group too');
          await copies(tester, 'copy output', 'beta');
          await copies(tester, 'copy input', '{\n  "path": "b.txt"\n}');
        });
      });
    });
    test('a click copies nothing', () async {
      await testNocterm('click', (tester) async {
        await drag(tester, 'Some text.', 'Some', 'Some');
        ClipboardManager.copy('before');
        final at = tester.terminalState.findText('Some text').single;
        await tester.tap(at.x, at.y);
        expect(ClipboardManager.paste(), 'before');
      });
    });
    test('ctrl+c copies selected input text and keeps it; the next ctrl+c clears', () async {
      final core = await Harness.create().core();
      var quits = 0;
      await testNocterm('input', (tester) async {
        await tester.pumpComponent(
          DenTui(messages: core.messages, send: core.send, info: core.info, onQuit: () => quits++),
        );
        await tester.enterText('my draft');
        final at = tester.terminalState.findText('draft').single;
        await tester.mouseMove(at.x, at.y, at.x + 5, at.y);
        await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
        expect(ClipboardManager.paste(), 'draft');
        expect(tester.terminalState, containsText(' Copied '));
        expect(inputLine(tester), 'my draft');
        await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
        expect(inputLine(tester), '');
        expect(quits, 0);
      });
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
      expect(tester.terminalState, isNot(containsText('saving…')));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
      expect(quits, 1);
      expect(tester.terminalState, containsText('saving…'), reason: 'stop handlers can hold the exit');
    });
  });
  test('a quit during a turn shows that den closes', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();
    addTearDown(messages.close);

    await testNocterm('quit in a turn', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info, onQuit: () {}));
      await tester.enterText('hi');
      await tester.sendEnter();
      expect(tester.terminalState.getText(), working);

      await tester.sendKeyEvent(ctrl(LogicalKey.keyD));

      expect(tester.terminalState, containsText('saving…'));
    });
  });
  test('the input is bare, as in pi; the rule above it tells when a turn runs (#68, #23)', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hello from echo.'},
      ]);
    final core = await h.core();

    await testNocterm('input', (tester) async {
      await pumpTui(tester, core);
      final lines = tester.terminalState.getText().split('\n');
      // Rule, empty input, rule, the footer: no prompt sign, no placeholder.
      expect(lines[lines.length - 4], '━' * 80);
      expect(lines[lines.length - 3].trim(), '');
      expect(lines[lines.length - 2], startsWith('─'));

      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      await tester.enterText('hi there');
      await tester.sendEnter();
      expect(tester.terminalState.getText(), working);
      await end;
      await tester.pump();
      expect(tester.terminalState, containsText(' ✓ done · 0s ━━'));
      expect(tester.terminalState, containsText('Hello from echo.'));
    });
  });
  test('thinking shows as dim italic Thinking... until a click or ctrl+o opens it (#64)', () async {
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

      final label = tester.terminalState.findText('Thinking...').single;
      final cell = tester.terminalState.getCellAt(label.x, label.y)!.style;
      expect(cell.fontStyle, FontStyle.italic);
      expect(cell.color, palette.dim);
      expect(tester.terminalState, isNot(containsText('idea 1')));
      expect(tester.terminalState, containsText('Answer.'));

      await ctrlO(tester);
      expect(tester.terminalState, containsText('idea 10'));
      expect(tester.terminalState, isNot(containsText('Thinking...')));
      await ctrlO(tester);
      await tester.tap(label.x, label.y);
      expect(tester.terminalState, containsText('idea 1'));
    });
  });
  test('ctrl+t opens and closes only the thinking, also what comes later', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('ctrl+t', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      Future<void> receive(Map<String, Object?> message) async {
        messages.add(message);
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
      }

      await receive({'type': 'thinking_delta', 'text': 'first idea'});
      await receive({'type': 'tool_call', ...readCall('c1', 'a.txt')});
      await receive({'type': 'tool_result', 'id': 'c1', 'content': 'alpha'});

      await tester.sendKeyEvent(ctrl(LogicalKey.keyT));
      expect(tester.terminalState, containsText('first idea'));
      expect(tester.terminalState, isNot(containsText('alpha')));
      await receive({'type': 'thinking_delta', 'text': 'second idea'});
      expect(tester.terminalState, containsText('second idea'));

      await tester.sendKeyEvent(ctrl(LogicalKey.keyT));
      expect(tester.terminalState, isNot(containsText('idea')));
    });
  });

  test('a reply renders as markdown; thinking stays plain and a file keeps its signs', () async {
    final h = Harness.create()
      ..file('notes.md', '# raw heading\n- raw item')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'notes.md'},
            },
          ],
        },
        {'text': reply},
      ]);
    final core = await h.core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('markdown', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'read it');
      await ctrlO(tester);

      final screen = tester.terminalState.getText();
      final state = tester.terminalState;
      // No `## ` for h2, bold, in the heading color.
      final heading = state.findText('Plan').single;
      expect(state.getCellAt(heading.x, heading.y)!.style.fontWeight, FontWeight.bold);
      expect(state.getCellAt(heading.x, heading.y)!.style.color, palette.accent);
      expect(screen, isNot(contains('## Plan')));
      // The markdown file that `read` shows keeps its `#`.
      expect(state.findText('# raw heading'), hasLength(1));
      // Bullets are `- ` in the bullet color; a line with the language stands above the code.
      final bullet = state.findText('- first').single;
      expect(state.getCellAt(bullet.x, bullet.y)!.style.color, palette.accent);
      final code = state.findText('print(42)').single;
      expect(state.getCellAt(code.x, code.y)!.style.color, palette.good);
      expect(screen, contains('──\u00a0dart\u00a0──'));
      expect(screen, isNot(contains('```')));
      expect(screen, isNot(contains('**')));
      // The tool output keeps its markdown signs.
      expect(screen, contains('- raw item'));
    });

    await testNocterm('plain thinking', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      messages.add({'type': 'thinking_delta', 'text': '## not a heading\n- not a list'});
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
      await ctrlO(tester);

      expect(tester.terminalState, containsText('## not a heading'));
      expect(tester.terminalState, containsText('- not a list'));
    });
  });
  test('a table is a grid with aligned columns; on a narrow screen its cells wrap', () async {
    final core = await Harness.create().core();
    const table =
        '| Part | Lines | What it does |\n|---|---:|---|\n'
        '| `a.dart` | 40 | Shows the folder and the name of the session |\n| **b** | 120 | 界 |';
    Future<List<String>> render(double width) async {
      final messages = StreamController<Map<String, Object?>>.broadcast();
      late List<String> lines;
      await testNocterm('table', size: Size(width, 24), (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
        messages.add({'type': 'text_delta', 'text': table});
        await Future<void>.delayed(Duration.zero);
        await tester.pump();
        lines = [for (final line in tester.terminalState.getText().split('\n')) line.trimRight()];
      });
      return lines.skip(lines.indexWhere((l) => l.contains('Part')) - 1).toList();
    }

    final wide = await render(80);
    expect(wide.take(7).map((l) => l.replaceAll('\u00a0', ' ')), [
      ' ╭────────┬───────┬────────────────────── copy table  TSV  CSV ──╮',
      ' │ Part   │ Lines │ What it does                                 │',
      ' ├────────┼───────┼──────────────────────────────────────────────┤',
      ' │ a.dart │    40 │ Shows the folder and the name of the session │',
      ' ├────────┼───────┼──────────────────────────────────────────────┤',
      startsWith(' │ b      │   120 │ 界'),
      ' ╰────────┴───────┴──────────────────────────────────────────────╯',
    ]);
    final narrow = await render(40);
    expect(narrow[3], ' │ a.dart │    40 │ Shows the folder  │');
    expect(narrow[4], startsWith(' │        │       │ and the name of'));
    expect(narrow.where((l) => l.startsWith(' ├')), hasLength(2), reason: 'a line between the rows');
  });
  test('a table that fits no grid shows a line for each cell; a narrow one keeps its first buttons', () async {
    final core = await Harness.create().core();
    Future<String> render(double width, String table) async {
      final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
      late String text;
      await testNocterm('narrow table', size: Size(width, 40), (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
        messages.add({'type': 'text_delta', 'text': table});
        await tester.pump();
        text = tester.terminalState.getText().replaceAll('\u00a0', ' ');
      });
      return text;
    }

    String row(String cell) => '|${[for (var i = 1; i < 9; i++) '$cell$i'].join('|')}|';
    final many = await render(40, '${row('col')}\n${'|---' * 8}|\n${row('one')}\n${row('two')}');
    expect(many, allOf(contains(' col1: one1'), contains(' col8: one8'), contains(' col8: two8')));
    expect(many, contains('── copy table  TSV  CSV ──'));

    final small = await render(24, '| a | b |\n|---|---|\n| 1 | 2 |');
    expect(small, allOf(contains('copy table'), isNot(contains('CSV')), contains('│ 1 │ 2')));
  });
  test('columnWidths cuts the widest columns first', () {
    expect(columnWidths([4, 10], 20), [4, 10]);
    expect(columnWidths([4, 30, 20], 34), [4, 15, 15]);
    expect(columnWidths([9, 9], 2), [3, 3]);
  });
  test('a list item can hold a code block and more than one paragraph', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();
    await testNocterm('item', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      messages.add({
        'type': 'text_delta',
        'text': '1. Build it:\n   ```sh\n   dart build\n   ```\n\n   Then wait.\n2. Try it.',
      });
      await Future<void>.delayed(Duration.zero);
      await tester.pump();
      final lines = [for (final line in tester.terminalState.getText().split('\n')) line.trimRight()];
      final at = lines.indexOf(' 1. Build it:');
      expect(lines[at + 1], startsWith('    ──\u00a0sh\u00a0──'));
      expect(lines[at + 2], '    dart build');
      expect(lines[at + 4], '    Then wait.');
      expect(lines[at + 5], ' 2. Try it.');
    });
  });
  test('markdown: inline code in color, a blank line between blocks, left padding (#65)', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast();

    await testNocterm('spacing', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      messages.add({'type': 'text_delta', 'text': 'One `x` here.\n\n- a\n- b\n\nTwo [docs](https://example.com).'});
      await Future<void>.delayed(Duration.zero);
      await tester.pump();

      final state = tester.terminalState;
      final lines = state.getText().split('\n');
      final one = lines.indexWhere((l) => l.contains('One'));
      expect(lines[one], startsWith(' One'), reason: 'left padding of 1');
      expect(lines[one + 1].trim(), '');
      expect(lines[one + 2].trim(), '- a');
      expect(lines[one + 3].trim(), '- b');
      expect(lines[one + 4].trim(), '');
      expect(lines[one + 5].trim(), 'Two docs (https://example.com).');
      final code = state.findText('x here').single;
      expect(state.getCellAt(code.x, code.y)!.style.color, palette.code);
      expect(state.getCellAt(code.x + 2, code.y)!.style.color, isNot(palette.code));
      final link = state.findText('docs').single;
      expect(state.getCellAt(link.x, link.y)!.style.color, LinkColor(palette.link, 'https://example.com'));
    });
  });
  test('a reply that streams in parts renders the same as one that arrives whole', () async {
    final core = await Harness.create().core();

    Future<String> render(List<String> parts) async {
      final messages = StreamController<Map<String, Object?>>.broadcast();
      late String screen;
      await testNocterm('stream', (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
        for (final part in parts) {
          messages.add({'type': 'text_delta', 'text': part});
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
        }
        screen = tester.terminalState.getStyledText().join('\n');
      });
      return screen;
    }

    final whole = await render([reply]);
    // Cut inside the bold markers, the list and the code fence.
    final parts = [for (var i = 0; i < reply.length; i += 7) reply.substring(i, (i + 7).clamp(0, reply.length))];
    expect(await render(parts), whole);
    expect(whole, contains('print(42)'));
  });
  test('/new clears the transcript and starts a new session', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Old reply.'},
      ]);
    final core = await h.core();
    final oldId = core.log.sessionId;

    await testNocterm('new session', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'old prompt');
      final session = core.messages.firstWhere((m) => m['type'] == 'session');
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/new');
      await tester.sendEnter();
      expect((await session)['id'], isNot(oldId));
      await done;
      await tester.pump();

      final screen = tester.terminalState.getText();
      expect(screen, isNot(contains('Old reply.')));
      expect(screen, isNot(contains('old prompt')));
    });
  });
  test('/new clears the session name in the sidebar', () async {
    final h = Harness.create();
    final core = await h.core();

    await testNocterm('new name', size: const Size(130, 24), (tester) async {
      await pumpTui(tester, core, home: h.root.path);
      final named = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/name old work');
      await tester.sendEnter();
      await named;
      await tester.pump();
      expect(tester.terminalState, containsText('│ old work'));

      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/new');
      await tester.sendEnter();
      await done;
      await tester.pump();

      expect(tester.terminalState, isNot(containsText('old work')));
    });
  });
  test('/new drops the old tool groups and closes the new ones', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();

    await testNocterm('new groups', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'old prompt');
      await ctrlO(tester);
      expect(tester.terminalState, containsText('alpha'));

      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText('/new');
      await tester.sendEnter();
      await done;
      await tester.pump();
      // The echo script starts again in the new session.
      await submit(tester, core, 'new prompt');

      expect(tester.terminalState.findText('Read 2 files'), hasLength(1));
      expect(tester.terminalState, isNot(containsText('alpha')));
      expect(tester.terminalState, isNot(containsText('old prompt')));
    });
  });
  group('/resume', () {
    /// Two old sessions in the work dir: "fix the footer" (thinking, text and
    /// a tool group) and, newer, one named "named work". Returns the core of
    /// a third, new session.
    Future<Core> twoOldSessions(Harness h) async {
      h
        ..file('a.txt', 'alpha')
        ..script([
          {
            'thinking': 'Let me look.',
            'text': 'Reading.',
            'tool_calls': [readCall('c1', 'a.txt'), readCall('c2', 'a.txt')],
          },
          {'text': 'Old answer.'},
          {'text': 'New answer.'},
        ]);
      final first = await h.core();
      final done = first.messages.firstWhere((m) => m['type'] == 'turn_end');
      first.send({'type': 'prompt', 'text': 'fix the footer'});
      await done;
      await first.close();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final second = await h.core();
      final named = second.messages.firstWhere((m) => m['type'] == 'command_end');
      second.send({'type': 'command', 'name': 'name', 'args': 'named work'});
      await named;
      await second.close();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return h.core();
    }

    Future<void> openPicker(NoctermTester tester, Core core) async {
      final listed = core.messages.firstWhere((m) => m['type'] == 'sessions');
      await tester.enterText('/resume');
      await tester.sendEnter();
      await listed;
      await tester.pump();
    }

    test('lists the sessions newest first; typing filters; esc closes', () async {
      final core = await twoOldSessions(Harness.create());

      await testNocterm('picker', (tester) async {
        await pumpTui(tester, core);
        await openPicker(tester, core);

        final screen = tester.terminalState.getText();
        expect(screen, contains('› named work'));
        expect(screen.indexOf('named work'), lessThan(screen.indexOf('fix the footer')));

        await tester.enterText('FOOT');
        expect(tester.terminalState, containsText('› fix the footer'));
        expect(tester.terminalState, isNot(containsText('named work')));

        await tester.sendEscape();
        expect(tester.terminalState, isNot(containsText('fix the footer')));
        expect(tester.terminalState, containsText('ctx '), reason: 'the picker closed');
      });
    });

    test('enter replays the session: text, thinking and tool groups; the next prompt appends to it', () async {
      final h = Harness.create();
      final core = await twoOldSessions(h);
      final logs = Directory('${h.dataDir}/sessions').listSync().whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      final oldLog = logs.first;

      await testNocterm('replay', (tester) async {
        await pumpTui(tester, core);
        await openPicker(tester, core);
        await tester.sendArrowDown();
        final session = core.messages.firstWhere((m) => m['type'] == 'session');
        await tester.sendEnter();
        await session;
        await tester.pump();

        final screen = tester.terminalState.getText();
        expect(screen, contains('┃ fix the footer'));
        expect(screen, contains('Thinking...'));
        expect(screen, contains('Reading.'));
        expect(screen, contains('Read 2 files'));
        expect(screen, contains('Old answer.'));
        await ctrlO(tester);
        expect(tester.terminalState, containsText('alpha'));
        expect(tester.terminalState, containsText('Let me look.'));

        await submit(tester, core, 'go on');
        expect(tester.terminalState, containsText('New answer.'));
        expect(oldLog.readAsStringSync(), contains('"text":"go on"'));
      });
    });
  });

  test('/model lists the models of every provider; typing filters; enter switches and the footer shows it', () async {
    final h = Harness.create();
    final ext = h.extension('two', r'''
      den.provider({ name = "alpha", context_window = 1000, stream = function() end,
        models = function() return { { id = "a-fast", name = "Fast" }, { id = "a-deep", context_window = 1048576 } } end })
      den.provider({ name = "beta", context_window = 1000, stream = function() end,
        models = function() return { { id = "b-small", context_window = 500 } } end })
    ''');
    final core = await h.core(extensions: [ext]);

    await testNocterm('model', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
      await tester.enterText('/model');
      await tester.sendEnter();
      await listed;
      await tester.pump();

      expect(tester.terminalState, containsText('alpha/a-fast'));
      expect(tester.terminalState, containsText('Fast'));
      expect(tester.terminalState.getText(), matches(RegExp(r'alpha/a-deep +1M')));
      expect(tester.terminalState, containsText('beta/b-small'));

      await tester.enterText('beta');
      expect(tester.terminalState, containsText('›   beta/b-small'));
      expect(tester.terminalState, isNot(containsText('alpha/a-fast')));

      final told = core.messages.firstWhere((m) => m['type'] == 'meter');
      await tester.sendEnter();
      await told;
      await tester.pump();

      final lines = tester.terminalState.getText().split('\n');
      expect(lines.last, matches(RegExp(r' b-small • medium   ctx +0%   ▾ $')));
      expect(core.info['provider'], 'beta');
    });
  });

  test(
    '/model opens at once and adds each list as it comes; the filter and the mark stay; esc keeps it closed',
    () async {
      final core = await Harness.create().core();
      final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
      void answer(List<String> models, [List<String>? loading]) => messages.add({
        'type': 'models',
        'models': [
          for (final m in models) {'provider': m.split('/').first, 'model': m.split('/').last},
        ],
        'loading': ?loading,
      });
      await testNocterm('loading models', (tester) async {
        await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
        await tester.enterText('/model');
        await tester.sendEnter();
        expect(tester.terminalState, containsText('loading the models …'));
        expect(tester.terminalState, isNot(containsText('no match')));

        await tester.enterText('t');
        answer(['fast/tone', 'fast/two'], ['slow', 'slower']);
        await tester.pump();
        expect(tester.terminalState, containsText('loading slow, slower …'));
        await tester.sendArrowDown();
        expect(tester.terminalState, containsText('›   fast/two'));
        answer(['fast/tone', 'fast/two', 'slow/other', 'slow/big'], ['slower']);
        await tester.pump();
        expect(tester.terminalState, containsText('›   fast/two'));
        expect(tester.terminalState, containsText('slow/other'));
        expect(tester.terminalState, isNot(containsText('slow/big')));

        await tester.sendEscape();
        answer(['fast/tone', 'fast/two', 'slow/other', 'slow/big']);
        await tester.pump();
        expect(tester.terminalState, isNot(containsText('switch the model')));
      });
    },
  );

  test('/model and /thinking mark the current value and the default; `default` finds it', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('marks', (tester) async {
      await tester.pumpComponent(
        DenTui(
          messages: messages.stream,
          send: (_) {},
          info: {
            ...core.info,
            'provider': 'slow', 'model': 'big', 'level': 'low', //
            'default_model': 'fast/big', 'default_level': 'high',
          },
        ),
      );
      Future<void> open(String command) async {
        await tester.enterText(command);
        await tester.sendEnter();
        if (command == '/model') {
          messages.add({
            'type': 'models',
            'models': [
              {'provider': 'fast', 'model': 'big', 'name': 'Big', 'context_window': 200000},
              {'provider': 'slow', 'model': 'big'},
            ],
          });
        }
        await tester.pump();
      }

      List<String> rows(String part) => [
        for (final line in tester.terminalState.getText().split('\n'))
          if (line.startsWith(RegExp(' [› ] [• ] .*$part'))) line.trim().replaceAll(RegExp(' {2,}'), ' | '),
      ];

      await open('/model');
      expect(rows('/big'), ['› | fast/big | Big · 200k · default', '• slow/big']);
      await tester.enterText('default');
      expect(rows('/big'), ['› | fast/big | Big · 200k · default']);
      await tester.sendEscape();

      await open('/thinking');
      expect(rows('low'), ['› • low']);
      expect(rows('high'), contains('high | default'));
      expect(tester.terminalState.findText('default'), hasLength(1));
      await tester.sendEscape();

      messages.add({
        'type': 'theme', 'theme': 'den', 'motion': 'full', 'icons': false, //
        'default_model': null, 'default_level': null,
      });
      await open('/thinking');
      expect(tester.terminalState, isNot(containsText('default')), reason: 'the last level counts now');
    });
  });

  test('/thinking opens a picker on the current level; /thinking <level> sets it at once', () async {
    final core = await Harness.create().core();

    await testNocterm('thinking', (tester) async {
      await pumpTui(tester, core);
      await tester.enterText('/thinking');
      await tester.sendEnter();
      await tester.pump();
      expect(tester.terminalState, containsText('› • medium'));
      expect(tester.terminalState, containsText('xhigh'));

      await tester.sendArrowDown();
      final picked = core.messages.firstWhere((m) => m['type'] == 'model');
      await tester.sendEnter();
      expect((await picked)['level'], 'high');
      await tester.pump();
      expect(tester.terminalState.getText().split('\n').last, contains('• high '));

      final typed = core.messages.firstWhere((m) => m['type'] == 'model');
      await tester.enterText('/thinking low');
      await tester.sendEnter();
      expect((await typed)['level'], 'low');

      await tester.enterText('/thinking max');
      await tester.sendEnter();
      await tester.pump();
      expect(
        tester.terminalState,
        containsText('error: /thinking does not accept "max"; it accepts: off, minimal, low'),
      );
      expect(core.info['level'], 'low');
    });
  });

  group('editor keys, as in pi', () {
    KeyboardEvent alt(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(alt: true));

    /// Types [text], presses [keys], types `|` and returns the input line.
    Future<String> after(NoctermTester tester, String text, List<KeyboardEvent> keys) async {
      await tester.enterText(text);
      for (final key in keys) {
        await tester.sendKeyEvent(key);
      }
      await tester.enterText('|');
      await tester.pump();
      final line = inputLine(tester);
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      return line;
    }

    test('Ctrl+arrows, Alt+arrows and Alt+B/F move by word', () async {
      final core = await Harness.create().core();
      await testNocterm('word moves', (tester) async {
        await pumpTui(tester, core);
        expect(await after(tester, 'one two.three', [ctrl(LogicalKey.arrowLeft)]), 'one two.|three');
        expect(await after(tester, 'one two', [alt(LogicalKey.arrowLeft), alt(LogicalKey.arrowLeft)]), '|one two');
        expect(await after(tester, 'one two', [alt(LogicalKey.keyB)]), 'one |two');
        final home = [ctrl(LogicalKey.keyA)];
        expect(await after(tester, 'one two', [...home, ctrl(LogicalKey.arrowRight)]), 'one| two');
        expect(await after(tester, 'one two', [...home, alt(LogicalKey.arrowRight)]), 'one| two');
        expect(await after(tester, 'one two', [...home, alt(LogicalKey.keyF), alt(LogicalKey.keyF)]), 'one two|');
      });
    });

    test('Ctrl+A and Ctrl+E go to the line start and end', () async {
      final core = await Harness.create().core();
      await testNocterm('line moves', (tester) async {
        await pumpTui(tester, core);
        expect(await after(tester, 'one two', [ctrl(LogicalKey.keyA)]), '|one two');
        expect(await after(tester, 'one two', [ctrl(LogicalKey.keyA), ctrl(LogicalKey.keyE)]), 'one two|');
      });
    });

    test(
      'Ctrl+W, Alt+Backspace, Ctrl+Backspace and Alt+D delete a word; Ctrl+U and Ctrl+K delete to the line ends',
      () async {
        final core = await Harness.create().core();
        await testNocterm('deletes', (tester) async {
          await pumpTui(tester, core);
          expect(await after(tester, 'one two', [ctrl(LogicalKey.keyW)]), 'one |');
          expect(await after(tester, 'one two  ', [alt(LogicalKey.backspace)]), 'one |');
          expect(await after(tester, 'one two', [ctrl(LogicalKey.backspace)]), 'one |');
          expect(await after(tester, 'one two', [ctrl(LogicalKey.keyA), alt(LogicalKey.keyD)]), '| two');
          expect(await after(tester, 'one two', [alt(LogicalKey.arrowLeft), ctrl(LogicalKey.keyU)]), '|two');
          expect(await after(tester, 'one two', [alt(LogicalKey.arrowLeft), ctrl(LogicalKey.keyK)]), 'one |');
        });
      },
    );
  });

  group('prompt history', () {
    test('up shows earlier prompts, down goes back to later ones and the draft', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
          {'text': 'Two.'},
        ]);
      final core = await h.core();

      await testNocterm('history', (tester) async {
        await pumpTui(tester, core);
        await submit(tester, core, 'first prompt');
        await submit(tester, core, 'second prompt');
        await tester.enterText('draft');

        await tester.sendArrowUp();
        expect(inputLine(tester), 'draft', reason: 'the first up goes to the start of the text');
        await tester.sendArrowUp();
        expect(inputLine(tester), 'second prompt');
        await tester.sendArrowUp();
        expect(inputLine(tester), 'first prompt');
        await tester.sendArrowUp();
        expect(inputLine(tester), 'first prompt', reason: 'the oldest prompt stays');
        await tester.sendArrowDown();
        expect(inputLine(tester), 'second prompt');
        await tester.sendArrowDown();
        expect(inputLine(tester), 'draft');
      });
    });
    test('up on a lower line of the input moves the cursor; up at the start shows the earlier prompt', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
        ]);
      final core = await h.core();
      final sent = <Map<String, Object?>>[];

      await testNocterm('history lines', (tester) async {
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
        await submit(tester, core, 'old prompt');
        await tester.enterText('top');
        await tester.sendKeyEvent(ctrl(LogicalKey.keyJ));
        await tester.enterText('middle');
        await tester.sendKeyEvent(ctrl(LogicalKey.keyJ));
        await tester.enterText('bottom');

        await tester.sendArrowUp();
        await tester.sendArrowUp();
        expect(tester.terminalState, containsText('middle'), reason: 'up moved the cursor, not the history');
        await tester.enterText('X');
        await tester.sendArrowDown();
        await tester.sendArrowDown();
        expect(tester.terminalState, containsText('bottom'), reason: 'down moved the cursor, not the history');
        await tester.sendArrowUp();
        await tester.sendArrowUp();
        await tester.sendArrowUp();
        await tester.sendArrowUp();
        expect(tester.terminalState, containsText('old prompt'));
        expect(tester.terminalState, isNot(containsText('middle')));
        await tester.sendArrowDown();
        await submit(tester, core, '');
        expect(sent.last, {'type': 'prompt', 'text': 'topX\nmiddle\nbottom'});
      });
    });
    test('the history of den 0.3.0, in prompts, moves to history', () {
      final h = Harness.create();
      PromptHistory.open(h.dataDir, h.workDir).add('remember me');
      Directory('${h.dataDir}/history').renameSync('${h.dataDir}/prompts');
      expect(PromptHistory.open(h.dataDir, h.workDir).prompts, ['remember me']);
      expect(Directory('${h.dataDir}/prompts').existsSync(), isFalse);
    });
    test('the history survives a restart in the same directory and is separate per directory', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
        ]);
      final other = Directory('${h.root.path}/other')..createSync();
      final core = await h.core();

      await testNocterm('before restart', (tester) async {
        await pumpTui(tester, core, history: PromptHistory.open(h.dataDir, h.workDir));
        await submit(tester, core, 'remember me');
      });
      await testNocterm('after restart', (tester) async {
        await pumpTui(tester, await h.core(), history: PromptHistory.open(h.dataDir, h.workDir));
        await tester.sendArrowUp();
        expect(inputLine(tester), 'remember me');
      });
      await testNocterm('other directory', (tester) async {
        await pumpTui(tester, await h.core(cwd: other.path), history: PromptHistory.open(h.dataDir, other.path));
        await tester.sendArrowUp();
        expect(inputLine(tester), isNot('remember me'));
      });
    });
  });

  group('completion popup (#69)', () {
    /// Types [text] into the input and waits for the command list.
    Future<void> type(NoctermTester tester, Core core, String text) async {
      final listed = core.messages.firstWhere((m) => m['type'] == 'commands');
      await tester.enterText(text);
      await listed;
      await tester.pump();
    }

    Future<void> key(NoctermTester tester, LogicalKey key) => tester.sendKeyEvent(KeyboardEvent(logicalKey: key));

    test('a / opens it under the input with names and descriptions; typing filters', () async {
      final core = await Harness.create().core();

      await testNocterm('open', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '/');
        final lines = tester.terminalState.getText().split('\n');
        final rule = lines.lastIndexWhere((l) => l.startsWith('─'));
        expect(lines[rule + 1], matches(RegExp(r'^ → changelog +Show what changed')));
        expect(tester.terminalState, containsText('Show what the model gets'), reason: '/context runs in the TUI');

        await tester.enterText('res');
        expect(tester.terminalState, containsText('→ resume'));
        expect(tester.terminalState, isNot(containsText('Show what the model gets')));

        await key(tester, LogicalKey.escape);
        expect(tester.terminalState, isNot(containsText('→')));
        expect(inputLine(tester), '/res');
      });
    });

    test('the descriptions stand in one column, also beside a long name', () async {
      final h = Harness.create();
      final ext = h.extension('long', '''
        local function none() end
        den.command("skill:tdd", none, { description = "Short one" })
        den.command("skill:improve-codebase-architecture", none, { description = "Long one" })
        den.command("skill:${'x' * 50}", none, { description = "Longer one" })
      ''');
      final core = await h.core(extensions: [ext]);

      await testNocterm('column', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '/skill');
        final columns = ['Short one', 'Long one', 'Longer one'].map((d) => tester.terminalState.findText(d).single.x);
        expect(columns.toSet(), hasLength(1));
        expect(tester.terminalState, containsText('skill:improve-codebase-architecture   '));
        expect(tester.terminalState, containsText('xx…'));
      });
    });

    test('Down marks the next match, Tab completes it, a space closes the popup', () async {
      final core = await Harness.create().core();

      await testNocterm('tab', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '/n');
        expect(tester.terminalState, containsText('→ name'));
        await key(tester, LogicalKey.arrowDown);
        expect(tester.terminalState, containsText('→ new'));
        await key(tester, LogicalKey.arrowUp);
        await key(tester, LogicalKey.tab);

        expect(inputLine(tester), '/name');
        expect(tester.terminalState, isNot(containsText('→')));
        await tester.enterText('fo');
        expect(inputLine(tester), '/name fo');
        expect(core.info['level'], 'medium', reason: 'plain Tab is not Shift+Tab');
      });
    });

    test('Enter runs the marked command', () async {
      final h = Harness.create();
      final ext = h.extension('hello', 'den.command("hello", function() return "hi from hello" end)');
      final core = await h.core(extensions: [ext]);

      await testNocterm('enter', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '/hel');
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEnter();
        await done;
        await tester.pump();

        expect(tester.terminalState, containsText('hi from hello'));
        expect(inputLine(tester), '');
      });
    });

    test('inside a text it offers the inline commands only; Enter completes, the next Enter sends', () async {
      final h = Harness.create()
        ..script([
          {'text': 'Done.'},
        ]);
      final ext = h.extension('two', '''
        den.command("help:me", function() end, { inline = true })
        den.command("helpless", function() end)
      ''');
      final core = await h.core(extensions: [ext]);

      await testNocterm('inline', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, 'check this /help');
        expect(tester.terminalState, containsText('→ help:me'));
        expect(tester.terminalState, isNot(containsText('helpless')));
        await tester.sendEnter();
        expect(inputLine(tester), 'check this /help:me');
        expect(tester.terminalState, isNot(containsText('→')));

        // In front of a text that is already there.
        await tester.sendKeyEvent(ctrl(LogicalKey.keyA));
        await type(tester, core, '/helple');
        expect(tester.terminalState, containsText('→ helpless'), reason: 'at the start every command works');
        await key(tester, LogicalKey.escape);
        await tester.sendKeyEvent(ctrl(LogicalKey.keyW));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyU));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyE));

        final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
        await tester.sendEnter();
        await done;
        final sent = h.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
        expect(sent['text'], 'check this /help:me');
      });
    });

    test('more than 10 matches show 10 rows and scroll', () async {
      final h = Harness.create();
      final ext = h.extension('many', '''
        for i = 10, 24 do den.command("zz" .. i, function() return "" end) end
      ''');
      final core = await h.core(extensions: [ext]);

      await testNocterm('many', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '/zz');
        int rows() => RegExp(r'zz\d\d').allMatches(tester.terminalState.getText()).length;
        expect(rows(), 10);
        expect(tester.terminalState, containsText('(1/15)'));

        await key(tester, LogicalKey.arrowUp);
        expect(tester.terminalState, containsText('→ zz24'));
        expect(tester.terminalState, containsText('(15/15)'));
        expect(rows(), 10);
      });
    });

    test('Tab after a space leaves the input alone', () async {
      final core = await Harness.create().core();

      await testNocterm('none', (tester) async {
        await pumpTui(tester, core);
        await tester.enterText('/name fo');
        await key(tester, LogicalKey.tab);
        expect(inputLine(tester), '/name fo');
      });
    });
  });
  group('look', () {
    const styled = '''
      den.on("session_start", function()
        den.ui.style({
          prompt = { background = "#2a2f3a" },
          code = { color = "#626875" },
          reply = { time = false },
        })
      end)
    ''';
    final stamp = RegExp(r'\d\d:\d\d · \d+\.\ds');

    test('den.ui.style changes the prompt band and the code color, and hides the end of a turn', () async {
      final h = Harness.create()
        ..script([
          {'text': reply},
        ]);
      final core = await h.core(extensions: [h.extension('look', styled)]);

      await testNocterm('styled', (tester) async {
        await pumpTui(tester, core);
        await submit(tester, core, 'show code');

        final state = tester.terminalState;
        final band = state.findText('show code').single;
        expect(band.x, 2, reason: 'the bar and one column of padding');
        // The band fills the whole line, but not the column of the scroll thumb, and the rows above and below.
        for (final (x, y) in [(1, band.y), (78, band.y), (1, band.y - 1), (1, band.y + 1)]) {
          expect(state.getCellAt(x, y)!.style.backgroundColor, const Color(0x2a2f3a));
        }
        final code = state.findText('print(42)').single;
        expect(state.getCellAt(code.x, code.y)!.style.color, const Color(0x626875));
        expect(state.getText(), isNot(contains(stamp)));
      });
    });

    test('without a style den has a look of its own: a band for the prompt, the time after a turn', () async {
      final h = Harness.create()
        ..script([
          {'text': reply},
        ]);
      final core = await h.core();

      await testNocterm('own', (tester) async {
        await pumpTui(tester, core);
        await submit(tester, core, 'show code');

        final state = tester.terminalState;
        final band = state.findText('┃ show code').single;
        expect(state.getCellAt(78, band.y)!.style.backgroundColor, palette.promptBackground);
        expect(state.getText(), contains(stamp));
      });
    });
  });
}
