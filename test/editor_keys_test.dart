import 'dart:async';

import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrl, pumpTui;

/// The cursor of the input moves as in pi.
void main() {
  Future<void> press(NoctermTester tester, List<LogicalKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyEvent(KeyboardEvent(logicalKey: key));
    }
  }

  Future<void> type(NoctermTester tester, String text) async {
    for (final (i, line) in text.split('\n').indexed) {
      if (i > 0) await tester.sendKeyEvent(ctrl(LogicalKey.keyJ));
      if (line.isNotEmpty) await tester.enterText(line);
    }
  }

  /// The rows of the input, with a `|` that this types at the cursor.
  Future<String> mark(NoctermTester tester) async {
    await tester.enterText('|');
    final lines = tester.terminalState.getText().split('\n');
    final end = lines.lastIndexWhere((l) => l.startsWith('─'));
    final start = lines.lastIndexWhere((l) => l.startsWith('━'), end);
    return lines.sublist(start + 1, end).map((l) => l.trim()).join('\n');
  }

  /// Runs [body] on a TUI whose history has [prompts].
  Future<void> input(Future<void> Function(NoctermTester tester) body, {List<String> prompts = const []}) async {
    final core = await Harness.create().core();
    final history = PromptHistory.memory();
    prompts.forEach(history.add);
    await testNocterm('input', (tester) async {
      await pumpTui(tester, core, history: history);
      await body(tester);
    });
  }

  final (up, down, home, end) = (LogicalKey.arrowUp, LogicalKey.arrowDown, LogicalKey.home, LogicalKey.end);

  test('Home and End go to the ends of the line, not of the text', () async {
    await input((tester) async {
      await type(tester, 'one\ntwo\nthree');
      await press(tester, [up, home]);
      expect(await mark(tester), 'one\n|two\nthree');
    });
    await input((tester) async {
      await type(tester, 'one\ntwo\nthree');
      await press(tester, [up, home, end]);
      expect(await mark(tester), 'one\ntwo|\nthree');
    });
  });

  test('a move by word stops at the end of a line', () async {
    await input((tester) async {
      await type(tester, 'one two\nthree');
      await press(tester, [home]);
      await tester.sendKeyEvent(ctrl(LogicalKey.arrowLeft));
      expect(await mark(tester), 'one two|\nthree');
    });
    await input((tester) async {
      await type(tester, 'one two\nthree');
      await press(tester, [up, end]);
      await tester.sendKeyEvent(ctrl(LogicalKey.arrowRight));
      expect(await mark(tester), 'one two\n|three');
    });
  });

  test('Up and Down keep the column over a short line, and Home forgets it', () async {
    await input((tester) async {
      await type(tester, 'first\nx\nthird');
      await press(tester, [up, up]);
      expect(await mark(tester), 'first|\nx\nthird');
    });
    await input((tester) async {
      await type(tester, 'first\nx\nthird');
      await press(tester, [up, home, up]);
      expect(await mark(tester), '|first\nx\nthird');
    });
  });

  test('Home on an empty line stays there, and Up then goes to the first column', () async {
    await input((tester) async {
      await type(tester, '\nx');
      await press(tester, [up, home]);
      await tester.sendKeyEvent(ctrl(LogicalKey.keyU));
      expect(await mark(tester), '|\nx');
    });
    await input((tester) async {
      await type(tester, 'first\n\nthird');
      await press(tester, [up, home, up]);
      expect(await mark(tester), '|first\n\nthird');
    });
  });

  test('Up and Down work in a text with a zero-width space at its start', () async {
    await input((tester) async {
      await type(tester, '\u200bhello\nx');
      await press(tester, [up, up, down, down, up]);
      expect(await mark(tester), contains('|'));
    });
    await input((tester) async {
      await type(tester, '\u200bhello');
      await press(tester, [up, down]);
      expect(await mark(tester), endsWith('hello|'));
    });
  });

  test('Up and Down move by the rows of a wrapped line', () async {
    // Three rows of the 80 columns.
    final text = List.filled(40, 'abcd').join(' ');
    await input((tester) async {
      await type(tester, text);
      await press(tester, [up]);
      expect((await mark(tester)).split('\n')[1], contains('|'));
    }, prompts: ['old']);
    await input((tester) async {
      await type(tester, text);
      await press(tester, [home, down, down]);
      expect((await mark(tester)).split('\n')[2], contains('|'), reason: 'no row holds the cursor');
    });
  });

  test('Up goes to the start of the text first, then to the history; Down comes back to the draft', () async {
    await input((tester) async {
      await type(tester, 'draft');
      await press(tester, [up]);
      expect(await mark(tester), '|draft');
    }, prompts: ['old']);
    await input((tester) async {
      await type(tester, 'draft');
      await press(tester, [up, up]);
      expect(await mark(tester), '|new', reason: 'the cursor is at the start, so the next Up goes on');
    }, prompts: ['old', 'new']);
    await input((tester) async {
      await type(tester, 'draft');
      await press(tester, [up, up, up, down, down]);
      expect(await mark(tester), 'draft|');
    }, prompts: ['old', 'new']);
  });

  test('an edited old prompt is a draft: Down does not replace it', () async {
    await input((tester) async {
      await press(tester, [up]);
      await tester.enterText('my ');
      await press(tester, [down, down]);
      expect(await mark(tester), 'my old|');
    }, prompts: ['old']);
  });

  test('Ctrl+Up and Ctrl+Down go from prompt to prompt, Ctrl+Home to the oldest text', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('prompts', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      for (final name in ['first', 'second', 'third']) {
        await tester.enterText('$name prompt');
        await tester.sendEnter();
        messages.add({'type': 'prompt', 'text': '$name prompt', 'steered': false});
        messages.add({'type': 'text_delta', 'text': List.generate(40, (i) => '$name $i').join('\n\n')});
        messages.add({'type': 'turn_end', 'text': ''});
        await tester.pump();
        await tester.pump();
      }
      Future<String> top(LogicalKey key) async {
        await tester.sendKeyEvent(ctrl(key));
        await tester.pump();
        return tester.terminalState.getText().split('\n').take(3).join('\n');
      }

      expect(await top(up), contains('third prompt'));
      expect(await top(up), contains('second prompt'));
      expect(await top(down), contains('third prompt'));
      expect(await top(home), isNot(contains('third')));
      expect(tester.terminalState, containsText('first prompt'));
    });
  });
}
