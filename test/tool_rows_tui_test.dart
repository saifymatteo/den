import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' show ClipboardManager, FontWeight, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, pumpTui, readCall, submit;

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

/// Runs [check] on a session where the model made [calls] in one reply, and again after a resume.
Future<void> liveAndResumed(List<Map<String, Object?>> calls, Future<void> Function(NoctermTester tester) check) async {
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
  final live = await h.core();
  await testNocterm('live', size: size, (tester) async {
    await pumpTui(tester, live);
    await submit(tester, live, 'go');
    await check(tester);
  });
  final id = live.log.sessionId;
  await live.close();
  final resumed = await h.core(resume: id);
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
      expect(rows(tester), ['▸ ✗ Read 2 files, called 1 tool', '  ✗ nope a.txt', '    unknown tool "nope"']);
      await click(tester, 'Read 2 files');
      expect(rows(tester), [
        '▾ ✗ Read 2 files, called 1 tool',
        '  ▸ ✓ read a.txt',
        '    ✗ nope a.txt',
        '      unknown tool "nope"',
        '  ▸ ✓ read b.txt',
      ]);
      await click(tester, 'Read 2 files');
      expect(rows(tester), hasLength(3));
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
      expect(rows(tester), ['▸ … Read 3 files', '  ✗ read c.txt', '    no', '  … read a.txt', '    running…']);
      await click(tester, 'Read 3 files');
      expect(rows(tester), [
        '▾ … Read 3 files',
        '    … read a.txt',
        '      running…',
        '  ▸ ✓ read b.txt',
        '    ✗ read c.txt',
        '      no',
      ]);
    });
  });
}
