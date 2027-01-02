import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/core/protocol.dart' show clientMessageProblem;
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
  bool background = false,
}) => {
  'type': 'form',
  'id': id,
  'from': 'asker',
  if (background) 'background': true,
  'title': ?title,
  'questions': [
    {'id': 'color', 'prompt': prompt, if (multiple) 'multiple': true, 'options': options},
  ],
};

/// A form with a single choice, a multiple choice and a question without a label.
const _three = <String, Object?>{
  'type': 'form',
  'id': 'f1',
  'from': 'asker',
  'title': 'Paint',
  'questions': [
    {
      'id': 'color',
      'label': 'Color',
      'prompt': 'Which color?',
      'options': [
        {'value': 'r', 'label': 'Red'},
        {'value': 'b', 'label': 'Blue', 'recommended': true},
      ],
    },
    {
      'id': 'rooms',
      'label': 'Rooms',
      'prompt': 'Which rooms?',
      'multiple': true,
      'options': [
        {'value': 'k', 'label': 'Kitchen'},
        {'value': 'h', 'label': 'Hall'},
        {'value': 's', 'label': 'Study'},
      ],
    },
    {
      'id': 'when',
      'prompt': 'When?',
      'options': [
        {'value': 'now', 'label': 'Now'},
      ],
    },
  ],
};

const _shiftTab = KeyboardEvent(logicalKey: LogicalKey.tab, modifiers: ModifierKeys(shift: true));

/// What a test does with the TUI: `receive` gives it a message of the core, and `sent` has what it sent since.
typedef _Tui = ({
  NoctermTester tester,
  Future<void> Function(Map<String, Object?> message) receive,
  List<Map<String, Object?>> sent,
  void Function() expectQuit,
});

/// [info] are more fields of the `session` message.
Future<void> _tui(
  Future<void> Function(_Tui tui) body, {
  Size size = const Size(80, 25),
  Map<String, Object?> info = const {},
}) async {
  final core = await Harness.create().core();
  await testNocterm('form', size: size, (tester) async {
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    final sent = <Map<String, Object?>>[];
    var quits = 0;
    await tester.pumpComponent(
      DenTui(messages: messages.stream, send: sent.add, info: {...core.info, ...info}, onQuit: () => quits++),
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

/// The rows of the form under its keys.
List<String> _page(NoctermTester tester) {
  final rows = _rows(tester);
  return rows.sublist(rows.indexWhere((row) => !_isKeys(row)));
}

/// The lines of keys, as one text.
String _keys(NoctermTester tester) => _rows(tester).takeWhile(_isKeys).join(' · ');

bool _isKeys(String row) => row.contains(' · ') || {'ctrl+n declines', 'N one to the question'}.contains(row);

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
        'asker: Paint · enter sends · space chooses · 1-3 choose · tab reviews',
        'esc cancels · ctrl+n declines · n adds a note · N one to the question',
        'Which color?',
        '› 1 ( ) Red',
        '2 ( ) Blue',
        'recommended · Like the sky',
        '3 ( ) Your own answer',
      ]);
      final at = tester.terminalState.findText('recommended').first;
      expect(tester.terminalState.getCellAt(at.x, at.y)!.style.color, palette.warning);

      await tester.sendArrowDown();
      expect(_page(tester)[2], '› 2 ( ) Blue');
      await tester.sendEnter();
      expect(sent, [_choice('f1', 'b')]);
      await receive({'type': 'form_closed', 'id': 'f1'});
      expect(_rows(tester), [''], reason: 'the input is back');
    });
  });

  test('ctrl+n declines a form and esc cancels it', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', title: null));
      expect(_rows(tester).first, startsWith('asker · enter sends'));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyN));
      await receive({'type': 'form_closed', 'id': 'f1'});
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
      await tester.enterText(' you, no 1');
      await tester.sendEnter();
      expect(sent, isEmpty);
      expect(_page(tester), [
        'Which color?',
        '1 ( ) Red',
        '2 ( ) Blue',
        'recommended · Like the sky',
        '3 ( ) Your own answer',
      ]);
      await tester.sendArrowDown();
      await tester.sendEnter();
      expect(sent, [_choice('f1', 'r')]);
      await receive({'type': 'form_closed', 'id': 'f1'});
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
      expect(_page(tester)[2], '› 2 ( ) Blue', reason: 'the mark stays');
      await receive({'type': 'form_closed', 'id': 'f1'});
      expect(_rows(tester).first, startsWith('asker: Three'));
      expect(_page(tester)[1], '› 1 ( ) Red');
      await receive({'type': 'form_closed', 'id': 'f3'});
      expect(_rows(tester), ['']);
      expect(sent, isEmpty);
    });
  });

  const altA = KeyboardEvent(logicalKey: LogicalKey.keyA, modifiers: ModifierKeys(alt: true));

  test(
    'a form in the background waits above the input, and alt+a opens it and sets it aside with its answers',
    () async {
      await _tui((tui) async {
        final (:tester, :receive, :sent, expectQuit: _) = tui;
        await tester.enterText('hel');
        await receive(_form('f1', multiple: true, background: true));
        await tester.enterText('lo 1');
        expect(inputLine(tester), 'hello 1');
        expect(tester.terminalState, containsText('a question waits for you · alt+a to answer · asker: Paint'));

        await tester.sendKeyEvent(altA);
        expect(_keys(tester), contains('alt+a sets it aside · esc cancels'));
        expect(tester.terminalState, isNot(containsText('waits for you')));
        await tester.enterText('2');
        await tester.enterText('n');
        await tester.enterText('Dark');
        await tester.sendKeyEvent(altA);
        expect(inputLine(tester), 'hello 1');

        await tester.sendKeyEvent(altA);
        expect(_page(tester), containsAllInOrder(['2 [x] Blue', 'note: Dark']));
        expect(sent, isEmpty);
      });
    },
  );

  test('forms in the background show one after another, and a later one waits again', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', title: 'One', background: true));
      await receive(_form('f2', title: 'Two', background: true));
      expect(tester.terminalState, containsText('2 forms wait for you · alt+a to answer · asker: One'));
      await tester.sendKeyEvent(altA);
      await tester.sendEnter();
      await receive({'type': 'form_closed', 'id': 'f1'});
      expect(_rows(tester).first, startsWith('asker: Two'));
      await tester.sendEscape();
      await receive({'type': 'form_closed', 'id': 'f2'});
      expect(_rows(tester), ['']);
      expect(sent, [
        _choice('f1', 'r'),
        {'type': 'form_answer', 'id': 'f2', 'action': 'cancel'},
      ]);
      await receive(_form('f3', background: true));
      expect(_rows(tester), ['']);
    });
  });

  test('a form that a turn waits for shows at once, also when one in the background is older', () async {
    await _tui((tui) async {
      final (:tester, :receive, sent: _, expectQuit: _) = tui;
      await receive(_form('f1', title: 'Later', background: true));
      await receive(_form('f2', title: 'Now'));
      expect(_rows(tester).first, startsWith('asker: Now'));
      expect(_keys(tester), isNot(contains('aside')));
      expect(tester.terminalState, containsText('a question waits for you'));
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
      expect(_rows(tester), containsAllInOrder(['↑ more', '›   ( ) Option 20', 'About 20', '( ) Your own answer']));
      expect(_rows(tester).length, lessThanOrEqualTo(10));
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

  test('a form with several questions: single and multiple choice, then a review, then the answers', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      expect(_page(tester).first, '› ○ Color   ○ Rooms   ○ Q3   Review');
      expect(_keys(tester), contains('enter chooses and goes on · space chooses · 1-3 choose · tab ←→ questions'));
      await tester.sendArrowDown();
      await tester.sendEnter();

      expect(_page(tester), [
        '✓ Color › ○ Rooms   ○ Q3   Review',
        'Which rooms?',
        '› 1 [ ] Kitchen',
        '2 [ ] Hall',
        '3 [ ] Study',
        '4 [ ] Your own answer',
      ]);
      expect(_keys(tester), contains('enter goes on · space turns on or off · 1-4 choose'));
      await tester.enterText('3');
      await tester.sendArrowUp();
      await tester.sendArrowUp();
      await tester.sendKey(LogicalKey.space);
      await tester.sendArrowDown();
      await tester.sendKey(LogicalKey.space);
      await tester.sendKey(LogicalKey.space);
      expect(_page(tester).sublist(2, 5), ['1 [x] Kitchen', '› 2 [ ] Hall', '3 [x] Study']);
      await tester.sendEnter();
      await tester.sendTab();

      expect(_page(tester), [
        '✓ Color   ✓ Rooms   ○ Q3 › Review',
        'Review your answers',
        '✓ Color: Blue',
        '✓ Rooms: Kitchen, Study',
        '○ When?: no answer',
        '› 1 Send',
        '1 question has no answer',
        '2 Ask for an explanation first',
        'of what your notes ask, or of the open questions',
      ]);
      expect(sent, isEmpty);
      await tester.sendEnter();
      expect(sent, [
        {
          'type': 'form_answer',
          'id': 'f1',
          'action': 'submit',
          'answers': {
            'color': {
              'values': ['b'],
            },
            'rooms': {
              'values': ['k', 's'],
            },
          },
        },
      ]);
      expect(clientMessageProblem(sent.single), isNull);
    });
  });

  test('the user goes back to a question, also from the review, and finds the answer there', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      await tester.enterText('2');
      await tester.sendArrowLeft();
      expect(_page(tester)[3], '› 2 (•) Blue');
      await tester.sendKey(LogicalKey.space);
      expect(_page(tester).first, startsWith('› ○ Color'));
      await tester.sendArrowLeft();
      expect(_page(tester)[1], 'Review your answers');
      await tester.sendArrowUp();
      expect(_keys(tester), contains('enter changes it'));
      await tester.sendEnter();
      expect(_page(tester)[1], 'When?');
      await tester.sendKeyEvent(_shiftTab);
      expect(_page(tester)[1], 'Which rooms?');
      await tester.sendArrowRight();
      await tester.sendArrowRight();
      expect(_page(tester)[1], 'Review your answers');
      expect(sent, isEmpty);
    });
  });

  test('each question takes an answer in own words: in place of the option, or beside several', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      await tester.sendKey(LogicalKey.space);
      await tester.enterText('3');
      expect(_page(tester).sublist(4), ['recommended', '› 3 ( ) Your own answer', 'Your own answer', '›']);
      expect(_keys(tester), 'asker: Paint · enter answers · esc goes back · shift+enter adds a line');
      await tester.enterText('Green, n');
      await tester.sendEscape();
      expect(_page(tester).sublist(2), [
        '1 (•) Red',
        '2 ( ) Blue',
        'recommended',
        '› 3 ( ) Your own answer',
        'Green, n',
      ]);
      await tester.sendEnter();
      await tester.enterText('o 2!');
      await tester.sendEnter();

      await tester.enterText('1');
      await tester.enterText('4');
      await tester.enterText('Attic');
      await tester.sendEnter();
      expect(_page(tester).sublist(1), [
        'Which rooms?',
        '1 [x] Kitchen',
        '2 [ ] Hall',
        '3 [ ] Study',
        '› 4 [x] Your own answer',
        'Attic',
      ]);
      await tester.sendEnter();
      await tester.sendTab();
      expect(_page(tester), containsAllInOrder(['✓ Color: "Green, no 2!"', '✓ Rooms: Kitchen, "Attic"']));
      await tester.sendEnter();
      expect(sent.single['answers'], {
        'color': {
          'own': {'text': 'Green, no 2!'},
        },
        'rooms': {
          'values': ['k'],
          'own': {'text': 'Attic'},
        },
      });
    });
  });

  test('n notes the option and N the question; a note is no answer', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      await tester.enterText('n');
      expect(_page(tester).sublist(5), ['3 ( ) Your own answer', 'Note to "Red"', '›']);
      await tester.enterText('Too loud');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyW));
      await tester.enterText('dark');
      await tester.sendEnter();
      await tester.enterText('N');
      await tester.enterText('Ask Ann');
      await tester.sendEscape();
      expect(_page(tester).sublist(1), [
        'Which color?',
        'note: Ask Ann',
        '› 1 ( ) Red',
        'note: Too dark',
        '2 ( ) Blue',
        'recommended',
        '3 ( ) Your own answer',
      ]);
      await tester.sendKeyEvent(_shiftTab);
      expect(_page(tester), containsAllInOrder(['○ Color: no answer', 'note: Ask Ann', 'note to Red: Too dark']));
      expect(_page(tester), contains('3 questions have no answer'));
      await tester.enterText('2');
      expect(sent, isEmpty);
      await tester.sendEnter();
      expect(sent, [
        {
          'type': 'form_answer',
          'id': 'f1',
          'action': 'submit',
          'answers': {
            'color': {
              'note': {'text': 'Ask Ann'},
              'option_notes': {
                'r': {'text': 'Too dark'},
              },
            },
          },
          'clarify': true,
        },
      ]);
      expect(clientMessageProblem(sent.single), isNull);
    });
  });

  test(
    'a form with one question: a number only chooses, and the review lets the user ask for an explanation',
    () async {
      await _tui((tui) async {
        final (:tester, :receive, :sent, expectQuit: _) = tui;
        await receive(_form('f1'));
        await tester.enterText('1');
        expect(_page(tester)[1], '› 1 (•) Red');
        expect(sent, isEmpty);
        await tester.sendEnter();
        expect(sent.removeLast(), _choice('f1', 'r'));
        await receive({'type': 'form_closed', 'id': 'f1'});

        await receive(_form('f2', multiple: true));
        await tester.sendEnter();
        expect(_page(tester).first, 'Review your answers', reason: 'nothing is chosen');
        await tester.sendArrowDown();
        await tester.sendEnter();
        expect(sent, [
          {'type': 'form_answer', 'id': 'f2', 'action': 'submit', 'answers': <String, Object?>{}, 'clarify': true},
        ]);
      });
    },
  );

  test('esc and ctrl+n ask once more when there are answers', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      await tester.enterText('1');
      await tester.sendEscape();
      expect(_rows(tester).first, 'esc again drops your answers and cancels · any other key goes back');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyN));
      expect(_keys(tester), contains('enter goes on'));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyN));
      expect(_rows(tester).first, 'ctrl+n again drops your answers and declines · any other key goes back');
      await tester.sendEnter();
      expect(_page(tester)[1], 'Which rooms?');
      await tester.sendEscape();
      expect(sent, isEmpty);
      await tester.sendEscape();
      expect(sent, [
        {'type': 'form_answer', 'id': 'f1', 'action': 'cancel'},
      ]);
    });
  });

  test('a question that is longer than the screen scrolls with the arrow keys', () async {
    await _tui(size: const Size(60, 12), (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', prompt: [for (var i = 1; i <= 12; i++) 'Line $i.'].join('\n')));
      expect(_rows(tester), containsAllInOrder(['↑ more', 'Line 12.', '› 1 ( ) Red', '↓ more']));
      for (var i = 0; i < 20; i++) {
        await tester.sendArrowUp();
      }
      expect(_rows(tester), containsAllInOrder(['Line 1.', 'Line 2.', '↓ more']));
      await tester.sendEnter();
      expect(sent, isEmpty, reason: 'the marked option was out of sight');
      expect(_rows(tester), contains('› 1 ( ) Red'));
      await tester.sendEnter();
      expect(sent, [_choice('f1', 'r')]);
    });
  });

  test('each page fits a small screen, and the tabs give way to the number of the question', () async {
    for (final size in const [Size(30, 12), Size(24, 8)]) {
      await _tui(size: size, (tui) async {
        final (:tester, :receive, :sent, expectQuit: _) = tui;
        await receive(_three);
        await tester.enterText('1');
        expect(_rows(tester), contains('2 of 3 › ○ Rooms'));
        expect(_rows(tester), contains('› 1 [ ] Kitchen'));
        await tester.enterText('4');
        await tester.enterText('Attic');
        expect(_rows(tester), contains('› Attic'));
        await tester.sendEnter();
        await tester.sendTab();
        await tester.sendTab();
        expect(_rows(tester), contains('› 1 Send'));
        expect(_rows(tester).length, lessThanOrEqualTo(size.height * 2 ~/ 3));
        await tester.sendEnter();
        expect(sent, hasLength(1));
      });
    }
  });

  test('the first ctrl+c clears the text field, and typing in between does not quit', () async {
    await _tui((tui) async {
      final (:tester, :receive, sent: _, :expectQuit) = tui;
      await receive(_three);
      await tester.enterText('n');
      await tester.enterText('one');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      await tester.enterText('two');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expect(_page(tester).last, '›');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      expectQuit();
    });
  });

  /// A form whose text field takes what the key of an extension inserts.
  final info = {
    'keys': [
      {'key': 'alt+v', 'action': 'app.clipboard.pasteImage', 'description': 'Paste'},
    ],
  };
  const altV = KeyboardEvent(logicalKey: LogicalKey.keyV, modifiers: ModifierKeys(alt: true));
  Map<String, Object?> image(int n) => {'type': 'insert', 'text': '[Image #$n] ', 'image': '/tmp/$n.png'};

  test('an image goes into the text field of the form, and the answer and each note have their own', () async {
    await _tui(info: info, (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_three);
      await tester.enterText('3');
      await tester.sendKeyEvent(altV);
      expect(sent, [
        {'type': 'key', 'key': 'alt+v'},
      ]);
      sent.clear();
      await receive(image(1));
      await tester.sendEnter();
      await tester.enterText('N');
      await tester.enterText('like ');
      await receive(image(3));
      await tester.enterText('or ');
      await receive(image(2));
      await tester.sendEnter();
      expect(_page(tester), contains('note: like [Image #3] or [Image #2]'));
      await tester.enterText('n');
      await receive(image(4));
      await receive(image(5));
      for (var i = 0; i < '[Image #5] '.length; i++) {
        await tester.sendBackspace();
      }
      await tester.sendEnter();
      expect(_page(tester), contains('note: [Image #4]'), reason: 'the user removed the last one');
      await tester.sendKeyEvent(_shiftTab);
      await tester.sendKeyEvent(_shiftTab);
      expect(
        _page(tester),
        containsAllInOrder([
          '✓ Color: "[Image #1]"',
          'note: like [Image #3] or [Image #2]',
          'note to Kitchen: [Image #4]',
        ]),
      );
      await tester.sendTab();
      await tester.sendKeyEvent(_shiftTab);
      await tester.sendEnter();
      expect(sent.single['answers'], {
        'color': {
          'own': {
            'images': [
              {'path': '/tmp/1.png'},
            ],
          },
        },
        'rooms': {
          'note': {
            'text': 'like [Image #3] or [Image #2]',
            'images': [
              {'path': '/tmp/3.png', 'mark': '[Image #3]'},
              {'path': '/tmp/2.png', 'mark': '[Image #2]'},
            ],
          },
          'option_notes': {
            'k': {
              'images': [
                {'path': '/tmp/4.png'},
              ],
            },
          },
        },
      });
    });
  });

  test('an image stays in the answer of a form that the user sets aside, also from the open text field', () async {
    await _tui(info: info, (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1', background: true));
      await tester.sendKeyEvent(altA);
      await tester.enterText('3');
      await receive(image(1));
      await tester.sendKeyEvent(altA);
      await receive(image(2));
      expect(inputLine(tester), '[Image #2]', reason: 'the form is aside, so the input has the focus');

      await tester.sendKeyEvent(altA);
      expect(_page(tester), contains('[Image #1]'));
      await tester.enterText('3');
      await tester.enterText('this');
      await tester.sendEnter();
      expect(sent.single['answers'], {
        'color': {
          'own': {
            'text': '[Image #1] this',
            'images': [
              {'path': '/tmp/1.png', 'mark': '[Image #1]'},
            ],
          },
        },
      });
    });
  });

  test('without an open text field, a key of an extension does nothing, and a late insert goes to the input', () async {
    await _tui(info: info, (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1'));
      await tester.sendKeyEvent(altV);
      expect(sent, isEmpty);
      await receive(image(1));
      expect(_rows(tester).first, startsWith('asker: Paint'));
      await receive({'type': 'form_closed', 'id': 'f1'});
      expect(inputLine(tester), '[Image #1]');
    });
  });

  test('esc asks before it drops an image, and a cancelled form sends none', () async {
    await _tui(info: info, (tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1'));
      await tester.enterText('n');
      await receive(image(1));
      await tester.sendEscape();
      await tester.sendEscape();
      expect(_keys(tester), startsWith('esc again drops your answers'));
      await tester.sendEscape();
      expect(sent, [
        {'type': 'form_answer', 'id': 'f1', 'action': 'cancel'},
      ]);
    });
  });

  test('a form whose answer the core refuses stays, so the user can correct it', () async {
    await _tui((tui) async {
      final (:tester, :receive, :sent, expectQuit: _) = tui;
      await receive(_form('f1'));
      await tester.enterText('3');
      await receive(image(1));
      await tester.sendEnter();
      await receive({'type': 'error', 'message': 'the image /tmp/1.png is gone'});
      expect(tester.terminalState, containsText('the image /tmp/1.png is gone'));
      await tester.sendKey(LogicalKey.space);
      await tester.sendKeyEvent(ctrl(LogicalKey.keyC));
      await tester.enterText('Green');
      await tester.sendEnter();
      expect(sent, hasLength(2));
      expect(sent.last['answers'], {
        'color': {
          'own': {'text': 'Green'},
        },
      });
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
      expect(_page(tester).first, 'Which color?');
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
