import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/scroll_thumb.dart';
import 'package:den/src/tui/widgets.dart' show passedTime;
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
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
  // One row too low for the room.
  double height = 25,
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
  test(
    'from 120 columns a sidebar of full height shows the info, and the statuses at its bottom; Ctrl+P hides it',
    () async {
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
        // A widget that shows takes the place of the item with the same data; an empty one does not.
        expect(tester.terminalState.findText('Context'), hasLength(1));
        // The statuses end the screen, under a line of their own.
        expect(lines.last, endsWith('│ job 1 runs${' ' * 28}'));
        expect(lines[lines.length - 2], endsWith('│${'─' * 39}'));
        // No background: the terminal can have one of its own.
        expect(tester.terminalState.getCellAt(100, 3)?.style.backgroundColor, isNull);
        // The input stands next to the sidebar.
        expect(lines.last, startsWith('${'─' * 80}│'));
        expect(lines[lines.length - 3], startsWith('${'━' * 80}│'));

        await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
        expect(tester.terminalState, isNot(containsText('Changed files')));
        expect(
          _lines(tester).last,
          matches(RegExp(r'^ w · main  +big • low   2 files \+130   50% context   job 1 runs   ▾ $')),
        );
        await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
        expect(tester.terminalState, containsText('Changed files'));
      });
    },
  );

  test('below 120 columns a line under the input opens a panel; a click, Ctrl+P and Esc work', () async {
    await _tui(119, _info(), (tester, receive, sent) async {
      final lines = _lines(tester);
      final row = lines.length - 1;
      expect(lines[row], matches(RegExp(r'^ w · main  +big • low   2 files \+130   50% context   job 1 runs   ▾ $')));
      expect(lines[row - 1], startsWith('──'));
      expect(tester.terminalState, isNot(containsText('Changed files')));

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

  test('a small screen shows the first item and keeps room for the transcript', () async {
    await _tui(20, _info(), height: 14, (tester, receive, sent) async {
      expect(_lines(tester).last, ' w · main         ▾ ');
      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, containsText('new session'));
      // The panel has a line above it and one above its statuses; the input has two.
      expect(_lines(tester).where((l) => l.startsWith(RegExp('━━|──'))), hasLength(4));
    });
  });

  test('the columns of the panel have no gap beside a high widget, and the statuses stand under a line', () async {
    Map<String, Object?> rows(String title, int count) => {
      'title': title,
      'rows': [
        for (var i = 0; i < count; i++) {'label': '$title $i'},
      ],
    };
    final info = _info(widgets: {'x/high': rows('High', 5), 'x/one': rows('One', 1), 'x/two': rows('Two', 1)});
    const places = [
      {'id': 'den/session', 'visible': false},
      {'id': 'den/model', 'visible': false},
      {'id': 'den/context', 'visible': false},
    ];
    await _tui(80, {...info, 'widget_places': places}, height: 40, (tester, receive, sent) async {
      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      final lines = _lines(tester);
      final top = lines.indexWhere((l) => l.startsWith(' High '));
      expect(lines[top - 1], '─' * 80);
      expect(
        [for (final l in lines.skip(top).take(9)) l.trimRight()],
        [
          matches(RegExp(r'^ High +One$')),
          matches(RegExp(r'^ High 0 +One 0$')),
          ' High 1',
          matches(RegExp(r'^ High 2 +Two$')),
          matches(RegExp(r'^ High 3 +Two 0$')),
          ' High 4',
          '',
          '─' * 80,
          ' job 1 runs',
        ],
      );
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
      expect(tester.terminalState.getText(), matches(RegExp(r'│ Context +50% ')));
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

  test('the user decides on the order; a hidden widget gives its data back to the item of den', () async {
    const places = [
      {'id': 'x/context', 'visible': false},
      {'id': 'gone/one', 'visible': true},
    ];
    await _tui(130, _info(places: places), (tester, receive, sent) async {
      expect(_lines(tester)[7], contains('│ Context'), reason: 'the context of den itself');
      expect(_lines(tester)[8], contains('━ 100k of 200k'));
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

  test('a status that tells of a problem goes before the others on a narrow screen', () async {
    final info = {
      ..._info(widgets: const {}),
      'status': {'memo': '3 memories', 'mcp': 'MCP · failed'},
      'status_colors': {'mcp': 'bad'},
    };
    await _tui(36, info, (tester, receive, sent) async {
      expect(_lines(tester).last, matches(RegExp(r'^ w · main +MCP · failed   ▾ $')));
    });
  });

  test('a thumb shows that the sidebar or the panel has more rows, and where', () async {
    final many = {
      for (var i = 0; i < 12; i++) 'x/w$i': {..._files, 'title': 'Files $i'},
    };
    for (final width in [130.0, 100.0]) {
      await _tui(width, _info(widgets: many), (tester, receive, sent) async {
        if (width < 120) await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
        List<int> thumb() => [
          for (final (y, line) in _lines(tester).indexed)
            if (line.endsWith('▐')) y,
        ];
        final top = thumb();
        expect(top, isNotEmpty);
        // The tester sends no wheel event to a list, so this moves it directly. The first thumb is of the transcript.
        final controller = tester.findAllComponents<ScrollThumb>().elementAt(1).controller;
        controller.jumpTo(controller.maxScrollExtent);
        await tester.pump();
        expect(thumb().last, greaterThan(top.last));
        expect(tester.terminalState, containsText('Files 11'));
      });
      await _tui(width, _info(), (tester, receive, sent) async {
        if (width < 120) await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
        expect(tester.terminalState, isNot(containsText('▐')), reason: 'all fits');
      });
    }
  });

  test('/widgets hides and moves an item at once in its part, and Esc saves the choice', () async {
    KeyboardEvent alt(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(alt: true));
    await _tui(130, _info(), (tester, receive, sent) async {
      await receive({'type': 'status', 'id': 'memo', 'text': '3 memories'});
      await tester.enterText('/widgets');
      // The popup of the commands takes the first Enter when it is open.
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      await tester.sendEnter();
      // The list, without the sidebar beside it.
      final list = [for (final line in _lines(tester)) line.split('│').first.trimRight()];
      expect(list.skip(list.indexOf(' Info')).take(10), [
        ' Info',
        ' › [x] Room            a picture, in the sidebar of a high screen',
        '   [x] Session         folder, branch and name',
        '   [x] Model           model and thinking level',
        '   [x] Context         how full the context is',
        '   [x] Changed files   x',
        '   [x] Context         x',
        '   [x] Jobs            bash · nothing to show now',
        ' Status',
        '   [x] Bash            job 1 runs',
      ]);

      Future<void> down(int times) async {
        for (var i = 0; i < times; i++) {
          await tester.sendArrowDown();
        }
      }

      // Room, Session, Model and Context of den stand before it.
      await down(4);
      expect(tester.terminalState, containsText('› [x] Changed files'));
      await tester.sendKeyEvent(alt(LogicalKey.arrowDown));
      expect(tester.terminalState, containsText('› [x] Changed files'));
      expect(_lines(tester)[7], contains('│ Context'));
      await tester.sendKeyEvent(alt(LogicalKey.arrowUp));
      expect(_lines(tester)[7], contains('│ Changed files'));
      await tester.sendKeyEvent(alt(LogicalKey.arrowDown));
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [ ] Changed files'));
      expect(tester.terminalState, isNot(containsText('│ Changed files')));

      // The last info does not go down to the statuses.
      await down(1);
      await tester.sendKeyEvent(alt(LogicalKey.arrowDown));
      expect(tester.terminalState, containsText('› [x] Jobs'));
      await down(1);
      await tester.sendEnter();
      expect(tester.terminalState, isNot(containsText('│ job 1 runs')));

      sent.clear();
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      expect(sent, [
        {
          'type': 'widgets',
          'set': [
            {'id': 'den/room', 'visible': true},
            {'id': 'den/session', 'visible': true},
            {'id': 'den/model', 'visible': true},
            {'id': 'den/context', 'visible': true},
            {'id': 'x/context', 'visible': true},
            {'id': 'x/files', 'visible': false},
            {'id': 'bash/jobs', 'visible': true},
            {'id': 'status:bash', 'visible': false},
            {'id': 'status:memo', 'visible': true},
            {'id': 'den/action', 'visible': true},
          ],
        },
      ]);
    });
  });

  test('a high sidebar starts with the room, whose lamp goes on while the agent works', () async {
    int lamp(NoctermTester tester) {
      // The wall right under the lamp.
      final wall = tester.terminalState.getCellAt(110, 2)!;
      expect(wall.char, '▀');
      return wall.style.color!.red;
    }

    await _tui(130, _info(), height: 26, (tester, receive, sent) async {
      final rest = lamp(tester);
      expect(_lines(tester)[6], contains('│ new session'));
      await receive({'type': 'prompt', 'text': 'go'});
      await Future<void>.delayed(const Duration(milliseconds: 700));
      await tester.pump();
      expect(lamp(tester), greaterThan(rest));
      await receive({
        'type': 'widget_places',
        'places': [
          {'id': 'den/room', 'visible': false},
        ],
      });
      expect(_lines(tester)[0], contains('│ new session'));
    });
    // Below 120 columns it shows nowhere, also not in the panel.
    await _tui(119, _info(), height: 40, (tester, receive, sent) async {
      await tester.sendKeyEvent(_ctrl(LogicalKey.keyP));
      expect(tester.terminalState, containsText('new session'));
      expect(tester.terminalState, isNot(containsText('▀')));
    });
  });

  test('/widgets hides the current action and changes the motion and the icons', () async {
    final word = matches(RegExp(r'━ [A-Z][a-z]+ · 0s ━━'));
    await _tui(100, _info(), (tester, receive, sent) async {
      await receive({'type': 'prompt', 'text': 'go'});
      expect(tester.terminalState.getText(), word);
      await tester.enterText('/widgets');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      await tester.sendEnter();
      // Up from the end: the icons, the motion, then the current action.
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.pageDown));
      expect(_lines(tester).last, startsWith(' w · main '));
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [x] Icons'));
      final shown = [for (final line in _lines(tester)) line.trim()];
      final above = shown.indexOf('Above the input');
      expect(shown.sublist(above, above + 5), [
        'Above the input',
        '[x] Current action  a word and the time',
        'Look',
        'Motion          full · enter changes it',
        '› [x] Icons           needs a nerd font',
      ]);
      expect(_lines(tester).last, startsWith(' \uf07b w · \ue0a0 main '));
      await tester.sendArrowUp();
      expect(tester.terminalState, containsText('›     Motion'));
      await tester.sendEnter();
      expect(tester.terminalState, containsText('calm · enter changes it'));
      await tester.sendArrowUp();
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [ ] Current action'));
      expect(tester.terminalState.getText(), isNot(word));

      sent.clear();
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
      expect((sent.first['set'] as List).last, {'id': 'den/action', 'visible': false});
      expect(sent.last, {
        'type': 'settings',
        'set': [
          {'extension': 'den', 'key': 'icons', 'value': true},
          {'extension': 'den', 'key': 'motion', 'value': 'calm'},
        ],
      });
    });
  });

  test(
    'the answer to an earlier save keeps a newer change in /widgets, and a failed save gives the old value',
    () async {
      const old = {'type': 'theme', 'theme': 'den', 'motion': 'full', 'icons': false};
      await _tui(100, _info(), (tester, receive, sent) async {
        await tester.enterText('/widgets');
        await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
        await tester.sendEnter();
        await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.pageDown));
        await tester.sendEnter();
        await receive(old);
        expect(_lines(tester).last, startsWith(' \uf07b w '));
        await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
        expect(sent.last['set'], [
          {'extension': 'den', 'key': 'icons', 'value': true},
        ]);
        expect(_lines(tester).last, startsWith(' \uf07b w '));
        await receive(old);
        expect(_lines(tester).last, startsWith(' w '));
      });
    },
  );

  test('a narrow line cuts a long problem and does not drop it', () async {
    final info = {
      ..._info(),
      'status': {'mcp': 'the server does not answer any more'},
      'status_colors': {'mcp': 'bad'},
    };
    await _tui(30, info, (tester, receive, sent) async {
      expect(_lines(tester).last, matches(RegExp(r'^ the server does not a\S*… +▾ $')));
    });
  });

  test('a full context still has its bar', () async {
    await _tui(120, _info(widgets: const {}), (tester, receive, sent) async {
      await receive({'type': 'meter', 'used': 200000, 'limit': 200000});
      await Future<void>.delayed(const Duration(seconds: 1));
      await tester.pump();
      expect(tester.terminalState.getText(), matches(RegExp(r'━+ 200k of 200k')));
    });
  });

  test('the time of a row', () {
    expect(passedTime(const Duration(seconds: 31)), '31s');
    expect(passedTime(const Duration(seconds: 124)), '2m04s');
    expect(passedTime(const Duration(minutes: 65)), '1h05m');
  });
}
