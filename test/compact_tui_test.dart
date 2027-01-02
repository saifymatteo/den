import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, pumpTui, submit;

const _running = '┃   … Compacting the context';
// Without the sidebar.
const _size = Size(99, 40);

/// The rows with text, without the scroll thumb, from the one that holds [first] to the rule above the input.
List<String> _rowsFrom(NoctermTester tester, String first) {
  final rows = tester.terminalState.getText().split('\n').map((row) => row.replaceAll('▐', '').trimRight()).toList();
  final start = rows.indexWhere((row) => row.contains(first));
  final end = rows.indexWhere((row) => row.contains('━━'), start);
  return rows.sublist(start, end).where((row) => row.isNotEmpty && row != '┃').toList();
}

void main() {
  /// A core with two turns, so there is something to compact. [beforeCompact] is the Lua body of a handler.
  Future<Core> twoTurns(Harness h, String beforeCompact) async {
    h.script([
      {'text': 'One.'},
      {'text': 'Two.'},
      {'text': 'Three.'},
    ]);
    final slow = h.extension('slow', 'den.on("before_compact", function() $beforeCompact end)');
    final core = await h.core(extensions: [slow]);
    await prompt(core, 'first');
    await prompt(core, 'second');
    return core;
  }

  /// Types `/compact` and waits until it runs. Returns its end.
  Future<Future<Object?>> start(NoctermTester tester, Core core) async {
    final runs = core.messages.firstWhere((m) => m['type'] == 'work');
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    await tester.enterText('/compact');
    await tester.sendEnter();
    await runs;
    await tester.pump();
    expect(tester.terminalState, isNot(containsText('/compact')));
    return done;
  }

  test(
    '/compact has a band at the end while it runs; the result takes its place, and a click opens the summary',
    () async {
      final core = await twoTurns(Harness.create(), 'den.sleep(300)');
      await testNocterm('compact', size: _size, (tester) async {
        await pumpTui(tester, core);
        await submit(tester, core, 'third');
        final done = await start(tester, core);
        expect(_rowsFrom(tester, 'Compacting the context'), [_running]);
        final place = tester.terminalState.findText('Compacting').first.y;

        await done;
        await tester.pump();
        final rows = _rowsFrom(tester, 'Compacted');
        expect(rows, [
          matches(RegExp(r'^┃ ▸ ✓ Compacted the context: \S+ → about \S+ tokens \(ctrl\+o to show the summary\)$')),
          startsWith('┃     A summary replaces 2 prompts and 0 tool calls.'),
          '┃     full.',
        ]);
        final title = tester.terminalState.findText('Compacted').single;
        expect(title.y, place);
        expect(tester.terminalState, isNot(containsText('Compacting')));

        await tester.tap(title.x, title.y);
        await tester.pump();
        expect(tester.terminalState, containsText('▾ ✓ Compacted the context'));
        expect(tester.terminalState, containsText('┃     [echo: '));
        final summary = tester.terminalState.findText('[echo: ').single;
        expect(
          tester.terminalState.getCellAt(summary.x, summary.y)!.style.backgroundColor,
          builtInThemes[defaultTheme]!.toolBackground,
        );
      });
    },
  );

  test('a /compact that fails or has nothing to do leaves no band', () async {
    final h = Harness.create();
    final core = await twoTurns(h, '''
      den.sleep(300)
      return { summary = "mine", keep = 1 }''');
    await testNocterm('fails', size: _size, (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'third');
      final done = await start(tester, core);
      expect(tester.terminalState, containsText(_running));
      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('/compact: nothing to compact'));
      expect(tester.terminalState, isNot(containsText('Compacting')));
      expect(tester.terminalState, isNot(containsText('Compacted')));
    });
  });

  test('a compaction inside a turn has the band too; a cancel takes it away', () async {
    final h = Harness.create();
    // After each reply the context is nearly full, so the next turn compacts first.
    final full = h.extension('full', '''
      den.provider({ name = "full", context_window = 1000, stream = function(request, emit)
        if request.purpose == "compact" then den.sleep(300) end
        emit({ type = "text", text = request.purpose == "compact" and "We spoke." or "Good." })
        emit({ type = "usage", input = 900, output = 1 })
      end })''');
    final core = await h.core(extensions: [full], provider: 'full');
    await testNocterm('turn', size: _size, (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'first');

      Future<Future<Object?>> compacts(String text) async {
        final runs = core.messages.firstWhere((m) => m['type'] == 'work');
        final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
        await tester.enterText(text);
        await tester.sendEnter();
        await runs;
        await tester.pump();
        expect(_rowsFrom(tester, '┃ $text'), ['┃ $text', _running]);
        return done;
      }

      final cancelled = await compacts('second');
      core.send({'type': 'cancel'});
      await cancelled;
      await tester.pump();
      expect(tester.terminalState, isNot(containsText('Compacting')));
      expect(tester.terminalState, isNot(containsText('Compacted')));

      await (await compacts('third'));
      await tester.pump();
      expect(_rowsFrom(tester, '┃ third').take(2), ['┃ third', startsWith('┃ ▸ ✓ Compacted the context: ')]);
      expect(tester.terminalState, isNot(containsText('Compacting')));
    });
  });

  test('a resumed session shows each compaction as the live one did', () async {
    final h = Harness.create();
    final core = await twoTurns(h, '');
    await testNocterm('live and resumed', size: _size, (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'third');
      Future<void> compact() async {
        await (await start(tester, core));
        await tester.pump();
      }

      await compact();
      await submit(tester, core, 'fourth');
      await compact();
      final live = _rowsFrom(tester, '┃ fourth').where((row) => row.startsWith('┃')).toList();
      expect(live, contains(startsWith('┃ ▸ ✓ Compacted the context: ')));

      // A session opens in one den at a time.
      await core.close();
      final resumed = await h.core(resume: core.log.sessionId);
      await pumpTui(tester, resumed);
      await tester.pump();
      expect(_rowsFrom(tester, '┃ fourth').where((row) => row.startsWith('┃')), live);
    });
  });

  test('the band stays at the end, and never shows together with the result', () async {
    final info = (await Harness.create().core()).info;
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    addTearDown(messages.close);
    await testNocterm('inside', size: _size, (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: info));
      Future<void> receive(Map<String, Object?> message) async {
        messages.add(message);
        await tester.pump();
      }

      await tester.enterText('hi');
      await tester.sendEnter();
      await receive({'type': 'prompt', 'text': 'hi', 'steered': false});
      await receive({'type': 'work', 'kind': 'compact'});
      // Such as an error of a handler.
      await receive({'type': 'error', 'message': 'oops'});
      expect(_rowsFrom(tester, '┃ hi'), ['┃ hi', ' error: oops', _running]);

      await receive({
        'type': 'compact', 'from': 'a', 'to': 'b', 'summary': 'We spoke.', //
        'before': 9000, 'after': 100, 'prompts': 2, 'tool_calls': 1,
      });
      expect(tester.terminalState, isNot(containsText('Compacting')), reason: 'never both');
      await receive({'type': 'work'});
      await receive({'type': 'text_delta', 'text': 'Good.'});
      expect(_rowsFrom(tester, 'Compacted'), [
        startsWith('┃ ▸ ✓ Compacted the context: '),
        startsWith('┃     A summary replaces 2 prompts and 1 tool call.'),
        '┃     full.',
        ' Good.',
      ]);
      await ctrlO(tester);
      await tester.pump();
      expect(tester.terminalState, containsText('┃     We spoke.'));
    });
  });
}
