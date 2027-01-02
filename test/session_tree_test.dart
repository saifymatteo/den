import 'dart:async';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' hide isEmpty;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'resume_command_test.dart' show command, oldSession, prompt, sessions;
import 'support/harness.dart';

/// A session of a `sessions` message, used last in [minute].
Map<String, Object?> session(String id, int minute, {String? fork, String? subagent}) => {
  'id': id,
  'label': 'work $id',
  'ts': '2027-01-01T00:${'$minute'.padLeft(2, '0')}:00Z',
  'parent': fork ?? subagent,
  'kind': fork != null
      ? 'fork'
      : subagent != null
      ? 'subagent'
      : null,
};

/// Opens `/resume` with [listed] and runs [body]. It gets the rows of the menu without the time, and what the TUI sent.
/// [current] is the session that is open.
Future<void> withMenu(
  List<Map<String, Object?>> listed,
  Future<void> Function(NoctermTester tester, List<String> Function() rows, List<Map<String, Object?>> sent) body, {
  String current = 'now',
}) async {
  final core = await Harness.create().core();
  final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  await testNocterm('resume', (tester) async {
    await tester.pumpComponent(
      DenTui(messages: messages.stream, send: sent.add, info: {...core.info, 'id': current, 'loaded': null}),
    );
    messages.add({'type': 'sessions', 'sessions': listed});
    await tester.pump();
    sent.clear();
    List<String> rows() => [
      for (final line in tester.terminalState.getText().split('\n'))
        if (RegExp(r'^(.*work \w+.*?) +\d{4}-\d\d-\d\d \d\d:\d\d *$').firstMatch(line) case final row?)
          row[1]!.substring(1),
    ];
    await body(tester, rows, sent);
  });
}

void main() {
  group('the `sessions` message', () {
    test('has the current session, its forks and its subagents, each with its parent', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
          {'text': 'Two.'},
        ]);
      final core = await h.core();
      await prompt(core, 'fix the footer');
      final original = core.log.sessionId;
      await h.cli(['--provider', 'echo', '--parent', original, '-p', 'look around']);
      await command(core, 'fork', '');
      final fork = core.log.sessionId;

      final list = {for (final s in await sessions(core)) s['label']: s};

      expect(list.keys, unorderedEquals(['fix the footer', 'fix the footer (fork)', 'look around']));
      expect(list['fix the footer'], allOf(containsPair('id', original), isNot(contains('parent'))));
      expect(
        list['fix the footer (fork)'],
        allOf(containsPair('id', fork), containsPair('parent', original), containsPair('kind', 'fork')),
      );
      expect(list['look around'], allOf(containsPair('parent', original), containsPair('kind', 'subagent')));
    });

    test('a fork of a fork has the fork as its parent; a fork of a subagent is a session of the user', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
          {'text': 'Two.'},
        ]);
      final core = await h.core();
      await prompt(core, 'fix the footer');
      await command(core, 'fork', '');
      final fork = core.log.sessionId;
      await command(core, 'fork', '');
      final second = core.log.sessionId;
      await h.cli(['--provider', 'echo', '--parent', fork, '-p', 'look around']);
      final agent = (await sessions(core)).singleWhere((s) => s['kind'] == 'subagent')['id'] as String;
      await command(core, 'resume', agent);
      await command(core, 'fork', '');
      final ofAgent = core.log.sessionId;

      final list = {for (final s in await sessions(core)) s['id']: (s['parent'], s['kind'])};

      expect(list[second], (fork, 'fork'));
      expect(list[agent], (fork, 'subagent'), reason: 'it is one after it went on, too');
      expect(list[ofAgent], (agent, 'fork'));
      await core.close();
      final (code, out, err) = await h.cli(['--provider', 'echo', '--continue', '-p', 'go on']);
      expect((code, out), (0, 'Two.\n'), reason: err);
      expect(core.log.file.readAsStringSync(), contains('"text":"go on"'));
    });

    test('leaves out a subagent from before, which has no parent', () async {
      final h = Harness.create()
        ..script([
          {'text': 'One.'},
        ]);
      await h.cli(['--provider', 'echo', '--session-dir', '${h.dataDir}/sessions/agents', '-p', 'look around']);
      await oldSession(h, ['fix the footer']);

      expect((await sessions(await h.core())).map((s) => s['label']), ['fix the footer']);
    });
  });

  group('/resume', () {
    test('shows forks and subagents under their parent; the group used last comes first', () async {
      await withMenu(
        [
          session('deep', 9, subagent: 'fork'),
          session('other', 8),
          session('agent', 5, subagent: 'old'),
          session('fork', 4, fork: 'old'),
          session('old', 1),
        ],
        (tester, rows, sent) async {
          expect(rows(), [
            '› work old',
            '  ├─ fork: work fork',
            '  │  └─ subagent: work deep',
            '  └─ subagent: work agent',
            '  work other',
          ]);
          await tester.sendArrowDown();
          await tester.sendArrowDown();
          await tester.sendEnter();
          expect(sent, [
            {'type': 'command', 'name': 'resume', 'args': 'deep'},
          ]);
        },
      );
    });

    test('a fork without its original stands at the top level; a subagent without its parent does not show', () async {
      await withMenu(
        [
          session('fork', 4, fork: 'gone'),
          session('agent', 3, subagent: 'gone'),
          session('below', 2, subagent: 'agent'),
          session('kept', 1, fork: 'agent'),
        ],
        (tester, rows, sent) async {
          expect(rows(), ['› fork: work fork', '  fork: work kept']);
        },
      );
    });

    test('marks the current session; enter on it only closes the menu', () async {
      await withMenu(current: 'mine', [session('mine', 5), session('fork', 4, fork: 'mine')], (
        tester,
        rows,
        sent,
      ) async {
        expect(rows(), ['  • work mine', '›   └─ fork: work fork'], reason: 'the first other session is marked');
        await tester.sendArrowUp();
        await tester.sendEnter();
        expect(rows(), isEmpty);
        expect(sent, isEmpty);
      });
    });

    test('with the current session alone there is nothing to open', () async {
      await withMenu(current: 'mine', [session('mine', 5)], (tester, rows, sent) async {
        expect(rows(), isEmpty);
        expect(tester.terminalState, containsText('no other session in this directory'));
      });
    });

    test('typing gives a flat list of matches, also by kind', () async {
      await withMenu([session('deep', 9, subagent: 'fork'), session('fork', 4, fork: 'old'), session('old', 1)], (
        tester,
        rows,
        sent,
      ) async {
        await tester.enterText('subagent');
        expect(rows(), ['› subagent: work deep']);
      });
    });

    test('the name of a fork does not say it twice', () async {
      await withMenu(
        [
          session('old', 1),
          {...session('x', 4, fork: 'old'), 'label': 'work old (fork)'},
        ],
        (tester, rows, sent) async {
          expect(rows(), ['› work old', '  └─ fork: work old']);
        },
      );
    });
  });
}
