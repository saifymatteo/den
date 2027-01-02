import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrl, inputLine;

Map<String, Object?> _form(
  String id, {
  String? title = 'Paint',
  String prompt = 'Which color?',
  List<Map<String, Object?>> options = const [
    {'value': 'r', 'label': 'Red'},
    {'value': 'b', 'label': 'Blue', 'description': 'Like the sky', 'recommended': true},
  ],
  bool multiple = false,
}) => {
  'type': 'form',
  'id': id,
  'from': 'asker',
  'title': ?title,
  'questions': [
    {'id': 'color', 'prompt': prompt, if (multiple) 'multiple': true, 'options': options},
  ],
};

/// What a test does with the TUI: `receive` gives it a message of the core, and `sent` has what it sent since.
typedef _Tui = ({
  NoctermTester tester,
  Future<void> Function(Map<String, Object?> message) receive,
  List<Map<String, Object?>> sent,
  void Function() expectQuit,
});

Future<void> _tui(Future<void> Function(_Tui tui) body, {Size size = const Size(80, 25)}) async {
  final core = await Harness.create().core();
  await testNocterm('form', size: size, (tester) async {
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    final sent = <Map<String, Object?>>[];
    var quits = 0;
    await tester.pumpComponent(
      DenTui(messages: messages.stream, send: sent.add, info: core.info, onQuit: () => quits++),
    );
    await body((
      tester: tester,
      receive: (m) async {
        expect(coreMessageProblem(m), isNull);
        messages.add(m);
        await tester.pump();
      },
      sent: sent,
      expectQuit: () => expect(quits, 1),
    ));
  });
}

/// The rows of the form, between the two rules around the input.
List<String> _rows(NoctermTester tester) {
  final lines = tester.terminalState.getText().split('\n').map((l) => l.trim()).toList();
  final end = lines.lastIndexWhere((l) => l.startsWith('─'));
  final start = lines.lastIndexWhere((l) => l.startsWith(RegExp('[─━]')), end - 1);
  return lines.sublist(start + 1, end);
}

Map<String, Object?> _choice(String id, String value) => {
  'type': 'form_answer',
  'id': id,
  'action': 'submit',
  'answers': {
    'color': {
      'values': [value],
    },
  },
};

void main() {
  final palette = builtInThemes[defaultTheme]!;

  test('a form takes the place of the input: the question, the options, and a mark at the recommended one', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1'));
      expect(_rows(tester), [
        'asker: Paint · enter answers · ctrl+n declines · esc cancels',
        'Which color?',
        '› Red',
        'Blue',
        'recommended · Like the sky',
      ]);
      final at = tester.terminalState.findText('recommended').first;
      expect(tester.terminalState.getCellAt(at.x, at.y)!.style.color, palette.warning);

      await tester.sendArrowDown();
      await tester.sendArrowDown();
      expect(_rows(tester)[3], '› Blue');
      await tester.sendEnter();
      expect(sent, [_choice('f1', 'b')]);
      expect(_rows(tester), [''], reason: 'the input is back');
    });
  });

  test('ctrl+n declines a form and esc cancels it', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', title: null));
      expect(_rows(tester).first, startsWith('asker · enter answers'));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyN));
      await receive(_form('f2'));
      await tester.sendEscape();
      expect(sent, [
        {'type': 'form_answer', 'id': 'f1', 'action': 'decline'},
        {'type': 'form_answer', 'id': 'f2', 'action': 'cancel'},
      ]);
    });
  });

  test('a form that opens while the user types keeps the text, and enter chooses nothing by surprise', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await tester.enterText('hello');
      await receive(_form('f1'));
      await tester.enterText(' you');
      await tester.sendEnter();
      expect(sent, isEmpty);
      await tester.sendArrowDown();
      await tester.sendEnter();
      expect(sent, [_choice('f1', 'r')]);
      expect(inputLine(tester), 'hello');
    });
  });

  test('forms show one after another, and one that the core closes goes', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', title: 'One'));
      await receive(_form('f2', title: 'Two'));
      await receive(_form('f3', title: 'Three'));
      expect(_rows(tester).first, startsWith('asker: One'));
      await tester.sendArrowDown();
      await receive({'type': 'form_closed', 'id': 'f2'});
      expect(_rows(tester)[3], '› Blue', reason: 'the mark stays');
      await receive({'type': 'form_closed', 'id': 'f1'});
      expect(_rows(tester).first, startsWith('asker: Three'));
      expect(_rows(tester)[2], '› Red');
      await receive({'type': 'form_closed', 'id': 'f3'});
      expect(_rows(tester), ['']);
      expect(sent, isEmpty);
    });
  });

  test('a form waits until an open menu closes', () async {
    await _tui((tui) async {
      final (:tester, :receive, sent: _, expectQuit: _) = tui;
      await tester.enterText('/thinking');
      await tester.sendEnter();
      await receive(_form('f1'));
      expect(_rows(tester).first, startsWith('thinking level'));
      await tester.sendEscape();
      expect(_rows(tester).first, startsWith('asker: Paint'));
    });
  });

  test('on a small screen the marked option stays in sight, and long texts wrap', () async {
    await _tui(size: const Size(40, 16), (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(
        _form(
          'f1',
          prompt: 'A question that is much too long for one line of this screen',
          options: [
            for (var i = 1; i <= 20; i++) {'value': '$i', 'label': 'Option $i', 'description': 'About $i'},
          ],
        ),
      );
      expect(_rows(tester), containsAllInOrder(['A question that is much too long for', 'one line of this screen']));
      for (var i = 1; i < 20; i++) {
        await tester.sendArrowDown();
      }
      expect(_rows(tester), containsAllInOrder(['› Option 20', 'About 20']));
      await tester.sendEnter();
      expect(sent, [_choice('f1', '20')]);
    });
  });

  test('a second ctrl+c quits also while a form shows', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, :expectQuit) = tui;
      await receive(_form('f1'));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expect(_rows(tester).first, startsWith('asker: Paint'));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expectQuit();
      expect(sent, isEmpty);
    });
  });

  test('a form that the screen cannot show yet is cancelled with a note', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', multiple: true));
      expect(sent, [
        {'type': 'form_answer', 'id': 'f1', 'action': 'cancel'},
      ]);
      expect(tester.terminalState, containsText('asker asks with a form that den cannot show yet'));
      expect(_rows(tester), ['']);
    });
  });

  test('a turn with a form, from the tool call to the answer of the user', () async {
    final h = Harness.create(context: false)
      ..script([
        {
          'text': '',
          'tool_calls': [
            {'id': 'c1', 'name': 'ask', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Good choice.'},
      ]);
    final ext = h.extension('asker', '''
      den.tool({ name = "ask", run = function()
        local options = { { value = "r", label = "Red" }, { value = "b", label = "Blue" } }
        local result = den.ui.form({ questions = { { id = "color", prompt = "Which color?", options = options } } })
        return "chose " .. result.answers.color.values[1]
      end })
    ''');
    final core = await h.core(extensions: [ext], forms: true);
    await testNocterm('turn', size: const Size(80, 25), (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info));
      final (form, end) = (
        core.messages.firstWhere((m) => m['type'] == 'form'),
        core.messages.firstWhere((m) => m['type'] == 'turn_end'),
      );
      await tester.enterText('go');
      await tester.sendEnter();
      await form;
      await tester.pump();
      expect(_rows(tester)[1], 'Which color?');
      await tester.sendArrowDown();
      await tester.sendEnter();
      await end;
      await tester.pump();
      expect(tester.terminalState, containsText('Good choice.'));
    });
    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], 'chose b');
  });
}
