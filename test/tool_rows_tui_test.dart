import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' show ClipboardManager, Color, FontWeight, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, palette, pumpTui, readCall, submit;

const size = Size(60, 50);

/// The rows of the bands on the screen, without the bar, the blank rows and the prompt `go`. A line between rows
/// shows as `---`.
List<String> rows(NoctermTester tester) => [
  for (final line in tester.terminalState.getText().split('\n'))
    if (line.startsWith('┃'))
      if (line.substring(2).replaceFirst(RegExp(r'[ ▐]+$'), '') case final row when row.isNotEmpty && row != 'go')
        row.replaceFirst(RegExp(r'^─{20,}$'), '---'),
];

/// Clicks on [text] and takes the mouse away, so no copy button shows.
Future<void> click(NoctermTester tester, String text) async {
  final at = tester.terminalState.findText(text).first;
  await tester.tap(at.x, at.y);
  await tester.hover(0, size.height.toInt() - 1);
}

/// Runs [check] on a session where the model made [calls] in one reply, and again after a resume. [lua]: the source of
/// an extension.
Future<void> liveAndResumed(
  List<Map<String, Object?>> calls,
  Future<void> Function(NoctermTester tester) check, {
  String lua = '',
}) async {
  final h = Harness.create();
  Directory('${h.workDir}/skills/tdd').createSync(recursive: true);
  h
    ..file('a.txt', 'alpha\n')
    ..file('b.txt', 'beta\n')
    ..file('skills/tdd/SKILL.md', 'Red, then green.\n')
    ..script([
      {'tool_calls': calls},
      {'text': 'Done.'},
    ]);
  final extensions = [h.extension('mine', lua)];
  final live = await h.core(extensions: extensions);
  await testNocterm('live', size: size, (tester) async {
    await pumpTui(tester, live);
    await submit(tester, live, 'go');
    await check(tester);
  });
  final id = live.log.sessionId;
  await live.close();
  final resumed = await h.core(extensions: extensions, resume: id);
  await testNocterm('resumed', size: size, (tester) async {
    await pumpTui(tester, resumed);
    await check(tester);
  });
}

/// Runs [check] on a TUI that gets the messages of `send`, for calls that still run.
Future<void> withMessages(
  Future<void> Function(NoctermTester tester, Future<void> Function(List<Map<String, Object?>> messages) send) check,
) async {
  final core = await Harness.create().core();
  final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
  await testNocterm('messages', size: size, (tester) async {
    await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: {...core.info, 'loaded': null}));
    await check(tester, (all) async {
      all.forEach(messages.add);
      await tester.pump();
    });
  });
}

/// The message of a `read` of [path] that starts; its id is the path.
Map<String, Object?> starts(String path) => {'type': 'tool_call', ...readCall(path, path)};

Map<String, Object?> ends(String id, String text, {bool isError = false}) => {
  'type': 'tool_result',
  'id': id,
  'content': text,
  'is_error': isError,
};

/// A call of `ask`, a top-level tool of [asks].
Map<String, Object?> askCall(String id, String question) => {
  'id': id,
  'name': 'ask',
  'input': {'q': question},
};

/// The source of a top-level tool with two lines of output, which fails for the question `bad`.
String asks({String more = ''}) =>
    '''
  den.tool({ name = "ask", top_level = true, $more run = function(input)
    if input.q == "bad" then error("no answer", 0) end
    return "one\\ntwo"
  end })
''';

void main() {
  test('a lone call shows as one row in bold, and one click opens its output', () async {
    await liveAndResumed([readCall('c1', 'a.txt')], (tester) async {
      expect(rows(tester), ['▸ ✓ read a.txt']);
      final name = tester.terminalState.findText('read').single;
      expect(tester.terminalState.getCellAt(name.x, name.y)!.style.fontWeight, FontWeight.bold);
      await click(tester, 'read a.txt');
      expect(rows(tester), ['▾ ✓ read a.txt', '    alpha']);
      await click(tester, 'read a.txt');
      expect(rows(tester), ['▸ ✓ read a.txt']);
      await ctrlO(tester);
      expect(rows(tester), ['▾ ✓ read a.txt', '    alpha']);
    });
  });

  test('the output of a lone call stays open when a second call makes it a group', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', 'alpha')]);
      await click(tester, 'read a.txt');
      await send([starts('b.txt'), ends('b.txt', 'beta')]);
      expect(tester.terminalState, containsText('▾ ✓ Read 2 files'));
      expect(tester.terminalState, containsText('alpha'));
      expect(tester.terminalState, isNot(containsText('beta')));
    });
  });

  test('a lone call has the copy buttons of one call', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', 'alpha')]);
      final row = tester.terminalState.findText('read a.txt').single;
      await tester.hover(row.x, row.y);
      await click(tester, 'copy output');
      expect(ClipboardManager.paste(), 'alpha');
      expect(rows(tester), contains('▸ ✓ read a.txt'), reason: 'still closed');
    });
  });

  test('a closed group has failed calls at the left edge; open, all calls stand in their order', () async {
    final calls = [
      readCall('c1', 'a.txt'),
      {...readCall('c2', 'a.txt'), 'name': 'nope'},
      readCall('c3', 'b.txt'),
    ];
    await liveAndResumed(calls, (tester) async {
      expect(rows(tester), ['▸ ✗ Read 2 files, called 1 tool', '---', '  ✗ nope a.txt', '    unknown tool "nope"']);
      await click(tester, 'Read 2 files');
      expect(rows(tester), [
        '▾ ✗ Read 2 files, called 1 tool',
        '---',
        '  ▸ ✓ read a.txt',
        '---',
        '    ✗ nope a.txt',
        '      unknown tool "nope"',
        '---',
        '  ▸ ✓ read b.txt',
      ]);
      await click(tester, 'Read 2 files');
      expect(rows(tester), hasLength(4));
    });
  });

  test('an error shows without the blank lines at its start, other output with them; a copy has them all', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', '\n \n  reason\nmore', isError: true)]);
      expect(rows(tester), ['▸ ✗ read a.txt', '      reason', '    … 1 more lines (click to open)']);
      await click(tester, 'read a.txt');
      expect(rows(tester), ['▾ ✗ read a.txt', '      reason', '    more']);
      final row = tester.terminalState.findText('read a.txt').single;
      await tester.hover(row.x, row.y);
      await click(tester, 'copy output');
      expect(ClipboardManager.paste(), '\n \n  reason\nmore');

      await send([
        {'type': 'text_delta', 'text': 'Next.'},
        starts('b.txt'),
        ends('b.txt', '\n\nbeta'),
      ]);
      await click(tester, 'read b.txt');
      final state = tester.terminalState;
      expect(state.findText('beta').single.y, state.findText('read b.txt').single.y + 3);
    });
  });

  test('an open group closes with a click, also when all its calls failed or run; closed, it has no sign', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', 'no', isError: true), starts('b.txt')]);
      final closed = ['  … Read 2 files', '---', '  ✗ read a.txt', '    no', '---', '  … read b.txt', '    running…'];
      expect(rows(tester), closed);
      await click(tester, 'Read 2 files');
      expect(rows(tester), closed, reason: 'it hides nothing');
      await ctrlO(tester);
      expect(rows(tester), [
        '▾ … Read 2 files',
        '---',
        '    ✗ read a.txt',
        '      no',
        '---',
        '    … read b.txt',
        '      running…',
      ]);
      await click(tester, 'Read 2 files');
      expect(rows(tester), closed);
    });
  });

  test('a closed group shows the calls that run below those that failed; open, they keep their place', () async {
    await withMessages((tester, send) async {
      await send([
        starts('a.txt'),
        starts('b.txt'),
        starts('c.txt'),
        ends('b.txt', 'no'),
        ends('c.txt', 'no', isError: true),
      ]);
      expect(rows(tester), [
        '▸ … Read 3 files',
        '---',
        '  ✗ read c.txt',
        '    no',
        '---',
        '  … read a.txt',
        '    running…',
      ]);
      await click(tester, 'Read 3 files');
      expect(rows(tester), [
        '▾ … Read 3 files',
        '---',
        '    … read a.txt',
        '      running…',
        '---',
        '  ▸ ✓ read b.txt',
        '---',
        '    ✗ read c.txt',
        '      no',
      ]);
    });
  });

  test('the buttons of a row stand in the line above it, those of the group above its line', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', 'alpha'), starts('b.txt'), ends('b.txt', 'no', isError: true)]);
      Future<void> copies(String text, String button, String copied) async {
        final at = tester.terminalState.findText(text).single;
        await tester.hover(at.x, at.y);
        final buttons = tester.terminalState.findText('copy').followedBy(tester.terminalState.findText('all '));
        expect({for (final button in buttons) button.y}, {at.y - 1}, reason: 'only those of this row');
        await click(tester, button);
        expect(ClipboardManager.paste(), copied);
      }

      await copies('Read 2 files', 'all output', '# read\nalpha\n\n# read\nno');
      await copies('read b.txt', 'copy output', 'no');
      await click(tester, 'Read 2 files');
      await copies('Read 2 files', 'all output', '# read\nalpha\n\n# read\nno');
      await copies('read a.txt', 'copy output', 'alpha');
    });
  });

  test('the line between rows has the line color of the theme, and a click on it does nothing', () async {
    await withMessages((tester, send) async {
      await send([starts('a.txt'), ends('a.txt', 'alpha'), starts('b.txt'), ends('b.txt', 'no', isError: true)]);
      final before = rows(tester);
      final row = tester.terminalState.findText('read b.txt').single;
      final line = tester.terminalState.getCellAt(20, row.y - 1)!;
      expect((line.char, line.style.color), ('─', palette.line));
      await tester.tap(20, row.y - 1);
      await tester.hover(0, 49);
      expect(rows(tester), before);
    });
  });

  const skill = 'skills/tdd/SKILL.md';

  /// The colors of the bar and of the background in the row of [text].
  (Color?, Color?) band(NoctermTester tester, String text) {
    final state = tester.terminalState;
    final row = state.findText(text).first.y;
    return (state.getCellAt(0, row)!.style.color, state.getCellAt(50, row)!.style.backgroundColor);
  }

  test('a skill stands at the left edge of its group, and the group line does not count it', () async {
    final calls = [readCall('c1', 'a.txt'), readCall('c2', skill), readCall('c3', 'b.txt')];
    await liveAndResumed(calls, (tester) async {
      expect(rows(tester), ['▸ ✓ Read 2 files  b.txt', '---', '▸ ✓ skill tdd']);
      expect(band(tester, 'skill tdd'), (palette.good, palette.toolBackground));
      final name = tester.terminalState.findText('skill tdd').single;
      expect(tester.terminalState.getCellAt(name.x, name.y)!.style.color, palette.extension);

      await click(tester, 'skill tdd');
      expect(rows(tester), ['▸ ✓ Read 2 files  b.txt', '---', '▾ ✓ skill tdd', '    Red, then green.']);
      await click(tester, 'skill tdd');
      await click(tester, 'Read 2 files');
      expect(rows(tester), [
        '▾ ✓ Read 2 files',
        '---',
        '  ▸ ✓ read a.txt',
        '---',
        '  ▸ ✓ read b.txt',
        '---',
        '▸ ✓ skill tdd',
      ]);
    });
  });

  test('a lone normal call beside a skill has no group line', () async {
    await liveAndResumed([readCall('c1', skill), readCall('c2', 'a.txt')], (tester) async {
      expect(rows(tester), ['▸ ✓ skill tdd', '---', '▸ ✓ read a.txt']);
      await ctrlO(tester);
      expect(rows(tester), ['▾ ✓ skill tdd', '    Red, then green.', '---', '▾ ✓ read a.txt', '    alpha']);
    });
  });

  test('a closed group shows failed calls and skills in call order, then those that run', () async {
    await withMessages((tester, send) async {
      await send([
        starts('skills/slow/SKILL.md'),
        starts('a.txt'),
        starts(skill),
        starts('b.txt'),
        ends('b.txt', 'no', isError: true),
        ends(skill, 'Red.'),
      ]);
      expect(rows(tester), [
        '  … Read 2 files',
        '---',
        '▸ ✓ skill tdd',
        '---',
        '  ✗ read b.txt',
        '    no',
        '---',
        '  … skill slow',
        '    running…',
        '---',
        '  … read a.txt',
        '    running…',
      ]);
    });
  });

  test('a group of only skills has the band of a skill; a skill that runs or failed colors the bar', () async {
    const gone = 'skills/gone/SKILL.md';
    await withMessages((tester, send) async {
      await send([starts(skill), ends(skill, 'Red.'), starts(gone)]);
      expect(band(tester, 'skill tdd'), (palette.accent, palette.extensionBackground));
      await send([ends(gone, 'text')]);
      expect(rows(tester), ['▸ ✓ skill tdd', '---', '▸ ✓ skill gone']);
      expect(band(tester, 'skill tdd'), (palette.extension, palette.extensionBackground));
      await send([starts('skills/bad/SKILL.md'), ends('skills/bad/SKILL.md', 'no', isError: true)]);
      expect(band(tester, 'skill tdd'), (palette.bad, palette.extensionBackground));
    });
  });

  test('the sign of the group line is that of its calls, and its buttons copy only these', () async {
    await withMessages((tester, send) async {
      await send([
        starts('a.txt'),
        ends('a.txt', 'alpha'),
        starts('b.txt'),
        ends('b.txt', 'beta'),
        starts(skill),
        ends(skill, 'no', isError: true),
      ]);
      expect(rows(tester), ['▸ ✓ Read 2 files  b.txt', '---', '  ✗ skill tdd', '    no']);
      expect(band(tester, 'Read 2 files').$1, palette.bad);
      final line = tester.terminalState.findText('Read 2 files').single;
      await tester.hover(line.x, line.y);
      await click(tester, 'all output');
      expect(ClipboardManager.paste(), '# read\nalpha\n\n# read\nbeta');
    });
  });

  test('thinking ends a group, also one of skills', () async {
    await withMessages((tester, send) async {
      await send([
        starts(skill),
        ends(skill, 'Red.'),
        {'type': 'thinking_delta', 'text': 'Hm.'},
        starts('a.txt'),
        ends('a.txt', 'alpha'),
      ]);
      expect(rows(tester), ['▸ ✓ skill tdd', '▸ ✓ read a.txt']);
      final state = tester.terminalState;
      final thinking = state.findText('Thinking...').single.y;
      expect(thinking, greaterThan(state.findText('skill tdd').single.y));
      expect(thinking, lessThan(state.findText('read a.txt').single.y));
    });
  });

  test('the calls of a top-level tool stand at the left edge, and the group line does not count them', () async {
    final calls = [readCall('c1', 'a.txt'), askCall('c2', 'why'), askCall('c3', 'bad'), readCall('c4', 'b.txt')];
    await liveAndResumed(lua: asks(), calls, (tester) async {
      final closed = ['▸ ✓ Read 2 files  b.txt', '---', '▸ ✓ ask why', '---', '  ✗ ask bad', '    no answer'];
      expect(rows(tester), closed);
      await click(tester, 'Read 2 files');
      expect(rows(tester), [
        '▾ ✓ Read 2 files',
        '---',
        '  ▸ ✓ read a.txt',
        '---',
        '  ▸ ✓ read b.txt',
        '---',
        '▸ ✓ ask why',
        '---',
        '  ✗ ask bad',
        '    no answer',
      ]);
      await click(tester, 'Read 2 files');
      await click(tester, 'ask why');
      expect(rows(tester), [...closed.take(2), '▾ ✓ ask why', '    one', '    two', ...closed.skip(3)]);
    });
  });

  test('several calls of top-level tools share one band, in the color of a skill', () async {
    await liveAndResumed(lua: asks(), [askCall('c1', 'why'), askCall('c2', 'how')], (tester) async {
      expect(rows(tester), ['▸ ✓ ask why', '---', '▸ ✓ ask how']);
      expect(band(tester, 'ask why'), (palette.extension, palette.extensionBackground));
    });
  });

  test('with open, the result of a top-level call starts open; a click closes it, and ctrl+o flips all', () async {
    final calls = [readCall('c1', 'a.txt'), askCall('c2', 'why'), readCall('c3', 'b.txt')];
    await liveAndResumed(lua: asks(more: 'open = true,'), calls, (tester) async {
      final group = ['▸ ✓ Read 2 files  b.txt', '---'];
      expect(rows(tester), [...group, '▾ ✓ ask why', '    one', '    two']);
      await click(tester, 'ask why');
      expect(rows(tester), [...group, '▸ ✓ ask why']);
      await ctrlO(tester);
      expect(tester.terminalState, containsText('alpha'));
      expect(tester.terminalState, containsText('▾ ✓ ask why'));
      await ctrlO(tester);
      expect(rows(tester), [...group, '▸ ✓ ask why']);
    });
  });

  test('open waits for the result, and does nothing for a normal tool and for an inner call', () async {
    await withMessages((tester, send) async {
      await send([
        {
          'type': 'tools',
          'tools': {
            'ask': {'top_level': true, 'open': true},
            'normal': {'open': true},
          },
        },
        {'type': 'tool_call', ...askCall('c1', 'why')},
        {'type': 'tool_output', 'id': 'c1', 'text': '1\n2\n3\n4\n5\n6'},
      ]);
      expect(tester.terminalState, containsText('… 2 more lines'));
      await send([ends('c1', 'one')]);
      expect(rows(tester), ['▾ ✓ ask why', '    one']);

      await send([
        {'type': 'text_delta', 'text': 'Next.'},
        {...askCall('c2', 'outer'), 'type': 'tool_call', 'name': 'normal'},
        {...askCall('c3', 'inner'), 'type': 'tool_call', 'parent': 'c2'},
        ends('c3', 'of the inner call'),
        ends('c2', 'of the outer call'),
      ]);
      expect(rows(tester).last, '▸ ✓ normal outer');
      await click(tester, 'normal outer');
      expect(rows(tester).skip(2), ['▾ ✓ normal outer', '  ▸ ✓ ask inner', '    of the outer call']);
    });
  });
}
