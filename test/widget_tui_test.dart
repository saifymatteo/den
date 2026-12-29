import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/widgets.dart' show passedTime;
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

const _files = {
  'title': 'Changed files',
  'count': '2',
  'summary': '2 files +130',
  'rows': [
    {
      'mark': 'M',
      'label': 'lib/src/a/very/deep/directory/tree/widgets.dart',
      'cut': 'start',
      'values': [
        {'text': '+42', 'color': '#8bd598'},
        {'text': '-7', 'color': '#ff5d73'},
      ],
    },
    {'mark': 'A', 'label': 'new.dart'},
  ],
};
const _context = {
  'title': 'Context',
  'count': '50%',
  'summary': '50% context',
  'replaces': 'meter',
  'rows': [
    {
      'bar': 0.5,
      'values': [
        {'text': '100k of 200k'},
      ],
    },
  ],
};
const _jobs = {'title': 'Jobs', 'replaces': 'bash', 'rows': <Object?>[]};

Map<String, Object?> _info({
  Map<String, Object?> widgets = const {'x/files': _files, 'x/context': _context, 'bash/jobs': _jobs},
  List<Object?> places = const [],
}) => {
  'cwd': '/w',
  'branch': 'main',
  'provider': 'echo',
  'model': 'big',
  'level': 'low',
  'levels': ['off', 'low', 'high'],
  'status': {'bash': 'job 1 runs'},
  'meter': {'used': 100000, 'limit': 200000},
  'widgets': widgets,
  'widget_places': places,
};

/// Runs [body] on a TUI of [width] columns. `receive` gives it a message of the core; `sent` has what it sent.
Future<void> _tui(
  double width,
  Map<String, Object?> info,
  Future<void> Function(
    NoctermTester tester,
    Future<void> Function(Map<String, Object?>) receive,
    List<Map<String, Object?>> sent,
  )
  body, {
  double height = 30,
}) => testNocterm('widgets', size: Size(width, height), (tester) async {
  final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
  final sent = <Map<String, Object?>>[];
  await tester.pumpComponent(DenTui(messages: messages.stream, send: sent.add, info: info));
  await body(tester, (m) async {
    messages.add(m);
    await tester.pump();
  }, sent);
});

KeyboardEvent _ctrl(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(ctrl: true));

List<String> _lines(NoctermTester tester) => tester.terminalState.getText().split('\n');

void main() {
  test('from 120 columns a sidebar shows the session, the widgets and the status items; Ctrl+P hides it', () async {
    await _tui(120, _info(), (tester, receive, sent) async {
      await receive({'type': 'name', 'name': 'fix the footer'});
      final lines = _lines(tester);
      final at = lines[0].indexOf('fix the footer');
      expect(at, 82);
      expect(
        [for (final l in lines.skip(1).take(6)) l.substring(at).trimRight()],
        ['/w', 'on main', '', matches(RegExp(r'^big +▰▱ low$')), 'echo', ''],
      );
      final widgets = lines.skip(7).toList();
      expect(widgets[0], matches(RegExp(r'[│ ] Changed files +2 *$')));
      // The path keeps its file name.
      expect(widgets[1], matches(RegExp(r'M …\S*tree/widgets\.dart \+42 -7 *$')));
      expect(widgets[2], matches(RegExp(r'A new\.dart *$')));
      expect(widgets[4], matches(RegExp(r'Context +50% *$')));
      expect(widgets[5], matches(RegExp(r'━+ 100k of 200k *$')));
      expect(tester.terminalState, isNot(containsText('Jobs')));
      // A widget that shows takes the place of its status item; an empty one does not.
      expect(tester.terminalState, isNot(containsText('50.0%')));
      expect(tester.terminalState.findText('job 1 runs').single.x, 82);
      // No background: the terminal can have one of its own.
      expect(tester.terminalState.getCellAt(100, 3)?.style.backgroundColor, isNull);
      // The input goes over the whole width and ends the screen.
      expect(lines.last, '─' * 120);
      expect(lines[lines.length - 3], '─' * 120);

      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, isNot(containsText('Changed files')));
      expect(
        _lines(tester).last,
        matches(RegExp(r'^ w · main · fix the footer · job 1 runs · .* 50\.0% .*\(echo\) big • low ')),
      );
      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, containsText('Changed files'));
    });
  });

  test('below 120 columns a row above the input opens a panel; a click, Ctrl+P and Esc work', () async {
    await _tui(119, _info(), (tester, receive, sent) async {
      final lines = _lines(tester);
      final row = lines.indexWhere((l) => l.startsWith(' 2 files +130 · 50% context '));
      expect(lines[row], endsWith('▾ '));
      expect(lines[row + 1], startsWith('──'));
      expect(tester.terminalState, isNot(containsText('Changed files')));
      expect(tester.terminalState, isNot(containsText('50.0%')));

      await tester.tap(5, row);
      expect(tester.terminalState, containsText('Changed files'));
      await receive({'type': 'prompt', 'text': 'go'});
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      expect(tester.terminalState, isNot(containsText('Changed files')));
      expect(sent, isEmpty, reason: 'the first Esc closes the panel, not the turn');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      expect(sent, [
        {'type': 'cancel'},
      ]);

      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, containsText('Changed files'));
    });
  });

  test('a small screen cuts the summary and keeps room for the transcript', () async {
    await _tui(20, _info(), height: 14, (tester, receive, sent) async {
      expect(tester.terminalState, containsText(' 2 files +130 …'));
      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, containsText('Changed files'));
      expect(_lines(tester).where((l) => l.startsWith('──')), hasLength(2));
    });
  });

  test('a click on a title folds the widget', () async {
    await _tui(130, _info(), (tester, receive, sent) async {
      final at = tester.terminalState.findText('Changed files').single;
      await tester.tap(at.x, at.y);
      expect(tester.terminalState, containsText('▸ Changed files'));
      expect(tester.terminalState, isNot(containsText('new.dart')));
      await tester.tap(at.x, at.y);
      expect(tester.terminalState, containsText('new.dart'));
    });
  });

  test('the widgets follow the messages of the core; with none the sidebar still names the session', () async {
    await _tui(130, _info(widgets: const {}), (tester, receive, sent) async {
      expect(tester.terminalState, containsText('new session'));
      expect(tester.terminalState, containsText('50.0%'));
      final started = DateTime.now().millisecondsSinceEpoch - 124000;
      await receive({
        'type': 'widget',
        'id': 'bash/jobs',
        'widget': {
          ..._jobs,
          'count': '1',
          'rows': [
            {'mark': '●', 'label': 'dart test', 'since': started},
          ],
        },
      });
      expect(tester.terminalState.getText(), matches(RegExp(r'│ ● dart test +2m0\ds')));
      expect(tester.terminalState, isNot(containsText('job 1 runs')));
      await receive({'type': 'widget', 'id': 'bash/jobs', 'widget': null});
      expect(tester.terminalState, isNot(containsText('dart test')));
      expect(tester.terminalState, containsText('job 1 runs'));
    });
  });

  test('the user decides on the order; a hidden widget gives its data back to the status items', () async {
    const places = [
      {'id': 'x/context', 'visible': false},
      {'id': 'gone/one', 'visible': true},
    ];
    await _tui(130, _info(places: places), (tester, receive, sent) async {
      expect(tester.terminalState, isNot(containsText('Context')));
      expect(tester.terminalState, containsText('50.0%'));
      await receive({
        'type': 'widget_places',
        'places': [
          {'id': 'x/context', 'visible': true},
        ],
      });
      expect(_lines(tester)[7], contains('│ Context'));
      expect(_lines(tester)[10], contains('│ Changed files'));
    });
  });

  test('/widgets hides and moves a widget at once, and Esc saves the choice', () async {
    KeyboardEvent alt(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(alt: true));
    await _tui(130, _info(), (tester, receive, sent) async {
      await tester.enterText('/widgets');
      // The popup of the commands takes the first Enter when it is open.
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [x] Changed files  x'));
      expect(tester.terminalState, containsText('  [x] Jobs           bash · nothing to show now'));

      await tester.sendKeyEvent(alt(LogicalKey.arrowDown));
      expect(tester.terminalState, containsText('› [x] Changed files'));
      expect(_lines(tester)[7], contains('│ Context'));
      await tester.sendKeyEvent(alt(LogicalKey.arrowUp));
      expect(_lines(tester)[7], contains('│ Changed files'));
      await tester.sendKeyEvent(alt(LogicalKey.arrowDown));
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [ ] Changed files'));
      expect(tester.terminalState, isNot(containsText('│ Changed files')));

      sent.clear();
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      expect(sent, [
        {
          'type': 'widgets',
          'set': [
            {'id': 'x/context', 'visible': true},
            {'id': 'x/files', 'visible': false},
            {'id': 'bash/jobs', 'visible': true},
          ],
        },
      ]);
    });
  });

  test('the time of a row', () {
    expect(passedTime(const Duration(seconds: 31)), '31s');
    expect(passedTime(const Duration(seconds: 124)), '2m04s');
    expect(passedTime(const Duration(minutes: 65)), '1h05m');
  });
}
