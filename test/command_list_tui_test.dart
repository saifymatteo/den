import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart' show Color, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrl, inputLine;

const _actions = [
  {'key': 'enter', 'label': 'output'},
  {'key': 'ctrl+x', 'label': 'stop'},
];

Map<String, Object?> _row(String id, String label, {String? color, String? value, String? group, int? since}) => {
  'id': id,
  'mark': '●',
  'label': label,
  'color': ?color,
  'group': ?group,
  'since': ?since,
  if (value != null)
    'values': [
      {'text': value, 'color': ?color},
    ],
};

Map<String, Object?> _list(List<Map<String, Object?>> rows, {List<Object?> actions = _actions}) => {
  'title': 'jobs',
  'empty': 'no background jobs',
  'rows': rows,
  'actions': actions,
};

/// What a test does with the TUI: `receive` gives it a message of the core, and `sent` has what it sent since.
typedef _Tui = ({
  NoctermTester tester,
  Future<void> Function(Map<String, Object?> message) receive,
  List<Map<String, Object?>> sent,
});

Future<void> _tui(Future<void> Function(_Tui tui) body, {Size size = const Size(80, 25)}) async {
  final core = await Harness.create().core();
  await testNocterm('list', size: size, (tester) async {
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    final sent = <Map<String, Object?>>[];
    await tester.pumpComponent(DenTui(messages: messages.stream, send: sent.add, info: core.info));
    await body((
      tester: tester,
      receive: (m) async {
        expect(coreMessageProblem(m), isNull);
        messages.add(m);
        await tester.pump();
      },
      sent: sent,
    ));
  });
}

/// The rows of the menu, from its top line to the rule under it.
List<String> _menu(NoctermTester tester) {
  final lines = tester.terminalState.getText().split('\n').map((l) => l.trim()).toList();
  final top = lines.indexWhere((l) => l.contains('type to filter'));
  return top < 0 ? const [] : [lines[top], ...lines.skip(top + 2).takeWhile((l) => !l.startsWith('─'))];
}

Future<void> _open(_Tui tui, Map<String, Object?> list) =>
    tui.receive({'type': 'command_end', 'name': 'jobs', 'text': null, 'list': list});

void main() {
  final palette = builtInThemes[defaultTheme]!;

  test('a list shows its rows as a menu: keys in the top line, headings, marks and values in colors', () async {
    await _tui((tui) async {
      final (:tester, receive: _, :sent) = tui;
      final started = DateTime.now().millisecondsSinceEpoch - 65000;
      await _open(
        tui,
        _list([
          _row('1', 'build', color: 'info', group: 'Running', since: started),
          _row('2', 'lint', color: 'bad', value: 'exit code 3', group: 'Over'),
        ]),
      );
      final [top, ...rows] = _menu(tester);
      expect(top, 'jobs · type to filter · enter output · ctrl+x stop · esc closes');
      expect(rows[0], 'Running');
      expect(rows[1], matches(r'^› ● build +1m0\ds$'));
      expect(rows[2], 'Over');
      expect(rows[3], matches(r'^● lint +exit code 3$'));
      Color? colorOf(String text) {
        final at = tester.terminalState.findText(text).first;
        return tester.terminalState.getCellAt(at.x, at.y)!.style.color;
      }

      expect(colorOf('● build'), palette.info);
      expect(colorOf('build'), palette.accent, reason: 'the marked row');
      expect(colorOf('● lint'), palette.bad);
      expect(colorOf('exit code'), palette.bad);

      await tester.enterText('code 3');
      expect(_menu(tester).skip(1), [matches(r'^› ● lint +exit code 3$')], reason: 'the filter finds a value too');
      await tester.sendEscape();
      expect(_menu(tester), isEmpty);
      expect(inputLine(tester), '');
      expect(sent, isEmpty);
    });
  });

  test('an action with confirm runs at the second press, and any other key cancels it', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent) = tui;
      final list = _list(
        [_row('1', 'build'), _row('2', 'lint')],
        actions: const [
          {'key': 'ctrl+d', 'label': 'deletes', 'confirm': true},
        ],
      );
      Future<void> press() => tester.sendKeyEvent(ctrl(LogicalKey.keyD));
      await _open(tui, list);
      const question = 'ctrl+d again deletes: build · any other key cancels';

      await press();
      expect(_menu(tester).last, question);
      await tester.sendEscape();
      expect(_menu(tester).last, '● lint', reason: 'the menu is still open');
      await press();
      await tester.sendArrowDown();
      expect(_menu(tester)[1], '› ● build', reason: 'the key only cancels');
      await press();
      await tester.enterText('l');
      expect(_menu(tester), hasLength(3), reason: 'it does not filter');
      expect(sent, isEmpty);

      await press();
      await receive({
        'type': 'list',
        'command': 'jobs',
        'list': {
          ...list,
          'rows': [_row('2', 'lint')],
        },
      });
      await press();
      expect(sent, isEmpty, reason: 'the first press was for another row');

      await press();
      await press();
      expect(sent, [
        {'type': 'action', 'command': 'jobs', 'key': 'ctrl+d', 'row': '2'},
      ]);
      expect(_menu(tester).last, '› ● lint');
    });
  });

  test('a key runs its action on the marked row; the list stays open and shows the new state', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent) = tui;
      await _open(tui, _list([_row('1', 'build', value: 'runs'), _row('2', 'lint', value: 'runs')]));
      await tester.sendArrowDown();
      await tester.sendKeyEvent(ctrl(LogicalKey.keyX));
      expect(sent, [
        {'type': 'action', 'command': 'jobs', 'key': 'ctrl+x', 'row': '2'},
      ]);
      await receive({
        'type': 'list',
        'command': 'jobs',
        'list': _list([
          _row('3', 'new', value: 'runs'),
          _row('1', 'build', value: 'runs'),
          _row('2', 'lint', value: 'over'),
        ]),
      });
      expect(_menu(tester).last, matches(r'^› ● lint +over$'), reason: 'the mark stays on the row');

      // A key without an action does nothing.
      sent.clear();
      await tester.sendKeyEvent(ctrl(LogicalKey.keyR));
      expect(sent, isEmpty);
    });
  });

  test('a text of an action shows as a page in place of the transcript; page down scrolls, esc closes all', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent) = tui;
      final list = _list([_row('1', 'build')]);
      await _open(tui, list);
      await tester.sendEnter();
      expect(sent.single, containsPair('key', 'enter'));
      final output = [for (var i = 100; i < 200; i++) 'line $i'].join('\n');
      await receive({'type': 'list', 'command': 'jobs', 'list': list, 'text': '```\n# no heading\n$output\n```'});
      expect(tester.terminalState, containsText('# no heading'));
      expect(tester.terminalState, containsText('line 105'));
      await tester.sendKey(LogicalKey.pageDown);
      await tester.sendKey(LogicalKey.pageDown);
      expect(tester.terminalState, isNot(containsText('line 105')));
      expect(_menu(tester), hasLength(2));

      await tester.sendEscape();
      expect(tester.terminalState, isNot(containsText('line 1')));
      expect(_menu(tester), isEmpty);

      // The answer to an action comes after the user closed the list.
      await receive({'type': 'list', 'command': 'jobs', 'list': list, 'text': 'too late'});
      expect(tester.terminalState, isNot(containsText('too late')));
      expect(_menu(tester), isEmpty);
    });
  });

  test('the error of an action shows at the list until the next action', () async {
    await _tui((tui) async {
      final (:tester, :receive, sent: _) = tui;
      final list = _list([_row('1', 'build')]);
      await _open(tui, list);
      await tester.sendEnter();
      await receive({'type': 'list', 'command': 'jobs', 'list': list, 'problem': 'the job is over'});
      expect(_menu(tester).last, 'the job is over');
      await receive({'type': 'list', 'command': 'jobs', 'list': list});
      expect(_menu(tester).last, 'the job is over', reason: 'a change of the rows does not hide it');
      await tester.sendEnter();
      expect(_menu(tester).last, startsWith('› ● build'));

      // Without a new list, the rows stay.
      await receive({'type': 'list', 'command': 'jobs', 'problem': 'no rows today'});
      expect(_menu(tester).skip(1), [startsWith('› ● build'), 'no rows today']);
    });
  });

  test('an open list asks again when it changed, and after a reload; another command does not touch it', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent) = tui;
      await receive({'type': 'list_changed', 'command': 'jobs'});
      expect(sent, isEmpty, reason: 'it is not open');
      await _open(tui, _list([_row('1', 'build', value: 'runs')]));
      await receive({'type': 'list_changed', 'command': 'mcp'});
      expect(sent, isEmpty);
      await receive({'type': 'list_changed', 'command': 'jobs'});
      await receive({'type': 'loaded', 'loaded': null});
      const ask = {'type': 'list', 'command': 'jobs'};
      expect(sent, [ask, ask]);
      await receive({
        'type': 'list',
        'command': 'mcp',
        'list': _list([_row('x', 'other')]),
      });
      expect(_menu(tester).last, contains('build'));
    });
  });

  test('an empty list says so, and no other menu closes for a list', () async {
    await _tui((tui) async {
      final (:tester, receive: _, :sent) = tui;
      await _open(tui, _list([]));
      expect(_menu(tester).skip(1), ['no background jobs']);
      await tester.sendEnter();
      expect(sent, isEmpty);
      await tester.sendEscape();

      await tester.enterText('/thinking');
      await tester.sendEnter();
      await _open(tui, _list([_row('1', 'build')]));
      expect(_menu(tester).first, startsWith('thinking level'));
      expect(tester.terminalState, containsText('/jobs is ready: close this menu and run it again'));
    });
  });

  test('a narrow screen cuts a long row and keeps its values', () async {
    await _tui(size: const Size(40, 20), (tui) async {
      await _open(tui, _list([_row('1', 'a command that is much too long for this screen', value: 'runs')]));
      expect(_menu(tui.tester).last, matches(r'^› ● a command that is.*… runs$'));
    });
  });
}
