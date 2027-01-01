import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/release_notes.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// Runs the command [text] in the TUI to its end.
Future<void> _run(NoctermTester tester, Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  await tester.enterText(text);
  await tester.sendEnter();
  await done;
  await tester.pump();
}

Future<void> _command(Core core, String name) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': ''});
  await done;
}

void main() {
  const failed = 'error: provider echo: echo: the script has no reply 1';

  test('an error says whether it ended a turn, and only such a one shows again after a resume', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension('bad', 'den.on("before_turn", function() error("no memory", 0) end)');
    final core = await h.core(extensions: [ext]);
    await prompt(core, 'hello');
    await _command(core, 'nope');
    expect(
      [
        for (final e in h.entries)
          if (e['type'] == 'error') (e['data'] as Map)['ends_turn'],
      ],
      [null, true, null],
      reason: 'the handler, the turn, the command',
    );
    final id = core.log.sessionId;
    await core.close();

    final resumed = await h.core(resume: id);
    await testNocterm('resumed', (tester) async {
      await tester.pumpComponent(DenTui(messages: resumed.messages, send: resumed.send, info: resumed.info));
      expect(tester.terminalState, containsText('┃ hello'));
      expect(tester.terminalState, containsText(failed));
      expect(tester.terminalState, isNot(containsText('no memory')));
      expect(tester.terminalState, isNot(containsText('/nope')));
    });
  });

  group('after a reload', () {
    /// A den with a conversation: a tool call, a reply, and a turn that failed.
    Future<Core> conversation({String more = ''}) async {
      final h = Harness.create()
        ..file('a.txt', 'alpha')
        ..script([
          {
            'tool_calls': [
              {
                'id': 'c1',
                'name': 'read',
                'input': {'path': 'a.txt'},
              },
            ],
          },
          {'text': 'Read it.'},
        ]);
      final ext = h.extension('mine', '''
        den.command("list", function() return "row one\\nrow two" end)
        den.setting("loud", { type = "bool", default = false, label = "Loud" })
        $more
      ''');
      return h.core(extensions: [ext]);
    }

    /// Shows [core], has the conversation with it, and leaves the results of commands behind.
    Future<void> talk(NoctermTester tester, Core core) async {
      final notes = ReleaseNotes.open(
        core.options.dataDir,
        Directory(core.options.dataDir),
        changelog: '## [1.0.0]\n\n- New things',
      );
      await tester.pumpComponent(
        DenTui(messages: core.messages, send: core.send, info: core.info, releaseNotes: notes),
      );
      for (final text in ['first', 'second']) {
        final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
        await tester.enterText(text);
        await tester.sendEnter();
        await end;
        await tester.pump();
      }
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: ModifierKeys(ctrl: true)));
      await _run(tester, core, '/list');
      await _run(tester, core, '/nope');
      for (final text in ['/changelog ', '/changelog other']) {
        await tester.enterText(text);
        await tester.sendEnter();
      }
      for (final text in ['row two', 'unknown command /nope', 'New things', '/changelog does not accept']) {
        expect(tester.terminalState, containsText(text));
      }
    }

    void expectConversation(NoctermTester tester) {
      for (final text in ['┃ first', 'alpha', 'Read it.', '┃ second', 'the script has no reply 3']) {
        expect(tester.terminalState, containsText(text));
      }
      for (final text in ['row one', '/nope', 'New things', '/changelog']) {
        expect(tester.terminalState, isNot(containsText(text)));
      }
    }

    test('only the conversation stays, open as it was, with the result and the errors of the reload', () async {
      final core = await conversation(
        more: '''
          den.on("shutdown", function() error("cannot save", 0) end)
          den.on("session_start", function(e) if e.resumed then error("cannot start", 0) end end)
        ''',
      );
      await testNocterm('reload', size: const Size(100, 60), (tester) async {
        await talk(tester, core);

        await _run(tester, core, '/reload');

        expectConversation(tester);
        expect(tester.terminalState, containsText('cannot save'));
        expect(tester.terminalState, containsText('cannot start'));
        expect(tester.terminalState.getText(), matches(RegExp(r'Reloaded \d+ extensions\.')));
      });
    });

    test('one that /extensions or /settings starts clears the same', () async {
      for (final message in [
        {
          'type': 'extensions',
          'set': {'clipboard': false},
        },
        {
          'type': 'settings',
          'set': [
            {'extension': 'mine', 'key': 'loud', 'value': true},
          ],
        },
      ]) {
        final core = await conversation();
        await testNocterm('${message['type']}', size: const Size(100, 60), (tester) async {
          await talk(tester, core);

          final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
          core.send(message);
          await done;
          await tester.pump();

          expectConversation(tester);
          expect(tester.terminalState.getText(), matches(RegExp(r'Reloaded \d+ extensions\.')));
        });
      }
    });
  });

  test('a reload keeps what extensions told the model, and compactions', () async {
    final info = (await Harness.create().core()).info;
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    addTearDown(messages.close);
    await testNocterm('kinds', size: const Size(100, 40), (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: info));
      for (final message in <Map<String, Object?>>[
        {'type': 'prompt', 'from': 'bash', 'text': 'job 1 ended', 'label': 'job 1', 'steered': false},
        {'type': 'turn_end', 'text': ''},
        {
          'type': 'compact', 'from': 'a', 'to': 'b', 'summary': 'We spoke.', //
          'before': 9000, 'after': 100, 'prompts': 2, 'tool_calls': 0,
        },
      ]) {
        messages.add(message);
      }
      await tester.pump();
      final before = tester.terminalState.getText();

      messages.add({'type': 'reload'});
      await tester.pump();

      expect(before, allOf(contains('▸ job 1'), contains('ompact')));
      expect(tester.terminalState.getText(), before);
    });
  });

  test('a reload that fails clears nothing', () async {
    final h = Harness.create();
    final ext = h.extension('mine', 'den.command("list", function() return "row one\\nrow two" end)');
    final core = await h.core(extensions: [ext]);
    await testNocterm('broken', size: const Size(100, 40), (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info));
      await _run(tester, core, '/list');
      h.extension('mine', 'den.command("list", function(');

      await _run(tester, core, '/reload');

      expect(tester.terminalState, containsText('row two'));
      expect(tester.terminalState, containsText('the old extensions stay'));
    });
  });
}
