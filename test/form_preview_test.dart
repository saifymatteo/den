import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/link.dart';
import 'package:image/image.dart' as img;
import 'package:nocterm/nocterm.dart' show ChangeNotifier, ListenableBuilder, Row, Size, SizedBox;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/fake_terminal.dart';
import 'support/harness.dart';

/// A form with an option `Option 1`, `Option 2`, … for each of [previews]; null: one without a preview.
Map<String, Object?> _form(List<Map<String, Object?>?> previews) => {
  'type': 'form',
  'id': 'f1',
  'from': 'asker',
  'questions': [
    {
      'id': 'q',
      'prompt': 'Which one?',
      'options': [
        for (final (i, preview) in previews.indexed) {'value': '$i', 'label': 'Option ${i + 1}', 'preview': ?preview},
      ],
    },
  ],
};

Map<String, Object?> _lines(int count, [String name = 'line']) => {
  'text': [for (var i = 1; i <= count; i++) '$name $i'].join('\n'),
};

/// Opens [form] on a screen of [size]. [narrower] runs after the screen became narrow.
Future<void> _show(
  Map<String, Object?> form,
  Future<void> Function(NoctermTester tester) body, {
  required Size size,
  FakeTerminal? terminal,
  Future<void> Function(NoctermTester tester)? narrower,
}) async {
  final core = await Harness.create().core();
  await terminal?.start();
  await testNocterm('preview', size: size, (tester) async {
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    final width = _Width(size.width);
    final tui = DenTui(messages: messages.stream, send: (_) {}, info: core.info, images: terminal?.images);
    await tester.pumpComponent(
      ListenableBuilder(
        listenable: width,
        builder: (_, _) => Row(
          children: [SizedBox(width: width.value, child: tui)],
        ),
      ),
    );
    expect(coreMessageProblem(form), isNull);
    messages.add(form);
    await tester.pump();
    await body(tester);
    if (narrower != null) {
      width.value = _narrow.width;
      await tester.pump();
      await narrower(tester);
    }
  });
}

List<String> _screen(NoctermTester tester) =>
    tester.terminalState.getText().split('\n').map((line) => line.trimRight()).toList();

/// The rows of the form, between the two rules around the input.
List<String> _rows(NoctermTester tester) {
  final lines = _screen(tester);
  final end = lines.lastIndexWhere((l) => l.startsWith('─'));
  final start = lines.lastIndexWhere((l) => l.startsWith(RegExp('[─━]')), end - 1);
  return lines.sublist(start + 1, end);
}

/// What stands at the right of the options.
List<String> _beside(NoctermTester tester) => [
  for (final row in _rows(tester).skipWhile((row) => !row.contains('Which one?')))
    if (row.contains('│')) row.split('│')[1].replaceFirst(' ', '').replaceFirst(RegExp(r' *▐? *$'), ''),
];

/// What stands below the options.
List<String> _below(NoctermTester tester) {
  final rows = _rows(tester);
  return [
    for (final row in rows.skip(rows.indexWhere((row) => row.contains('┄')) + 1))
      row.replaceFirst(' ', '').replaceFirst(RegExp(r' *▐$'), ''),
  ];
}

/// The width of the screen, which a test can change.
class _Width extends ChangeNotifier {
  _Width(this._value);
  double _value;
  double get value => _value;
  set value(double value) {
    _value = value;
    notifyListeners();
  }
}

const _wide = Size(110, 30);
const _narrow = Size(60, 30);

void main() {
  test('the preview of the marked option stands beside the options, and changes with the mark', () async {
    final form = _form([
      {'text': '  /\\\n /  \\\n/____\\'},
      null,
      {'text': 'a\tb\n\t日本\tc\n日\tx'},
    ]);
    await _show(size: _wide, form, (tester) async {
      final options = _rows(tester).where((row) => row.contains('Option')).toList();
      expect(options.first, contains('› 1 ( ) Option 1'));
      expect(_beside(tester).take(3), ['  /\\', ' /  \\', '/____\\']);
      final height = _rows(tester).length;

      await tester.sendArrowDown();
      expect(_beside(tester).first, 'No preview');
      expect(_rows(tester), hasLength(height), reason: 'the form does not jump');

      await tester.sendArrowDown();
      expect(_beside(tester).take(3), ['a       b', '        日本    c', '日      x']);
      expect(_rows(tester), hasLength(height));

      await tester.sendArrowDown();
      expect(_rows(tester).join(), contains('› 4 ( ) Your own answer'));
      expect(_beside(tester), everyElement(isEmpty));
      expect(_rows(tester), hasLength(height));
    });
  });

  for (final (name, size, preview) in [('wide', _wide, _beside), ('narrow', _narrow, _below)]) {
    test('on a $name screen, d and u scroll a long text, and the top names the keys', () async {
      await _show(size: size, _form([_lines(40), _lines(2, 'short')]), (tester) async {
        final height = _rows(tester).length;
        final rowOfOption = _screen(tester).indexWhere((row) => row.contains('2 ( ) Option 2'));
        expect(height, lessThanOrEqualTo(20));
        expect(_rows(tester).join(' '), contains('d/u scroll the preview'));
        expect(preview(tester).first, 'line 1');
        final shown = preview(tester).length;

        await tester.enterText('d');
        expect(preview(tester).first, 'line ${shown ~/ 2 + 1}');
        for (var i = 0; i < 10; i++) {
          await tester.enterText('d');
        }
        expect(preview(tester).last, 'line 40');
        await tester.enterText('u');
        expect(preview(tester).last, 'line ${40 - shown ~/ 2}');

        await tester.sendArrowDown();
        expect(preview(tester).first, 'short 1');
        expect(_rows(tester).join(' '), isNot(contains('d/u')));
        expect(_rows(tester), hasLength(height));
        expect(_screen(tester).indexWhere((row) => row.contains('2 ( ) Option 2')), rowOfOption);

        await tester.sendArrowUp();
        expect(preview(tester).first, 'line 1', reason: 'it starts again at the top');
      });
    });
  }

  test('a narrow screen shows the preview below the options, also a small one with the marked option', () async {
    await _show(size: _narrow, _form([_lines(2), _lines(3, 'other')]), (tester) async {
      final rows = _rows(tester);
      expect(rows.indexWhere((row) => row.contains('Your own')), lessThan(rows.indexWhere((row) => row.contains('┄'))));
      expect(_below(tester), ['line 1', 'line 2', '']);
    });
    for (final size in const [Size(50, 14), Size(30, 12), Size(24, 8), Size(90, 8)]) {
      await _show(size: size, _form([for (var i = 1; i <= 9; i++) _lines(30, 'row $i,')]), (tester) async {
        final height = _rows(tester).length;
        for (var i = 1; i <= 9; i++) {
          final rows = _rows(tester).join('\n');
          expect(rows, contains('› $i ( ) Option $i'), reason: '$size');
          expect(rows, contains('row $i, 1'), reason: '$size');
          expect(_rows(tester), hasLength(height));
          expect(height, lessThanOrEqualTo(size.height * 2 ~/ 3));
          await tester.sendArrowDown();
        }
      });
    }
  });

  test('a line that is too long wraps, and a resize moves the preview and keeps the mark', () async {
    final long = [for (var i = 1; i <= 30; i++) 'word$i'].join(' ');
    final form = _form([
      null,
      {'text': '$long\nend'},
    ]);
    await _show(
      size: _wide,
      form,
      (tester) async {
        await tester.sendArrowDown();
        expect(_beside(tester).where((row) => row.isNotEmpty).join(' '), '$long end');
      },
      narrower: (tester) async {
        expect(_below(tester).where((row) => row.isNotEmpty).join(' '), '$long end');
        expect(_rows(tester).join(), contains('› 2 ( ) Option 2'));
      },
    );
  });

  test('the preview stays while the user writes a note, and d goes into the note', () async {
    for (final size in [_wide, _narrow]) {
      await _show(size: size, _form([_lines(40), null]), (tester) async {
        await tester.enterText('n');
        await tester.enterText('add');
        final rows = _rows(tester).join('\n');
        expect(rows, contains('› add'));
        expect(rows, contains('line 1'));
        expect(rows, contains('› 1 ( ) Option 1'));
        expect(_rows(tester).length, lessThanOrEqualTo(20));
      });
    }
  });

  group('the image of a preview', () {
    late String path;
    setUp(() {
      path = '${Harness.create().workDir}/a.png';
      File(path).writeAsBytesSync(img.encodePng(img.Image(width: 400, height: 400)));
    });
    Map<String, Object?> form() => _form([
      {'text': 'A red door\nand a wall', 'image': path},
      _lines(2),
    ]);

    int placeholders(NoctermTester tester) => _screen(tester).where((line) => line.contains('\u{10EEEE}')).length;

    for (final (name, size) in [('wide', _wide), ('narrow', _narrow)]) {
      test('shows in the terminal on a $name screen, under its link, and the form does not jump', () async {
        final terminal = FakeTerminal.ghostty();
        await _show(size: size, form(), terminal: terminal, (tester) async {
          final height = _rows(tester).length;
          for (var tries = 0; placeholders(tester) == 0 && tries < 500; tries++) {
            await tester.pump(const Duration(milliseconds: 10));
          }
          expect(placeholders(tester), greaterThan(3));
          expect(_rows(tester), hasLength(height));
          expect(_rows(tester).join(), isNot(contains('A red door')));
          expect(_rows(tester).join(), contains('› 1 ( ) Option 1'));
          await tester.sendArrowDown();
          expect(placeholders(tester), 0);
          expect(_rows(tester), hasLength(height));
          expect(height, lessThanOrEqualTo(20));
        });
      });
    }

    test('is a link and its text where the terminal cannot draw', () async {
      await _show(size: const Size(200, 30), form(), (tester) async {
        expect(_beside(tester).take(3), [path, 'A red door', 'and a wall']);
        final at = tester.terminalState.findText(path).first;
        final color = tester.terminalState.getCellAt(at.x, at.y)!.style.color! as LinkColor;
        expect(color.target, '${Uri.file(path)}');
      });
    });

    test('that is gone shows the reason and its text', () async {
      File(path).deleteSync();
      for (final terminal in [FakeTerminal(), FakeTerminal.ghostty()]) {
        // The temp path of macOS is long, and the reason must fit in one row.
        await _show(size: const Size(300, 30), form(), terminal: terminal, (tester) async {
          expect(_beside(tester).take(3), ['$path · the file does not exist', 'A red door', 'and a wall']);
        });
      }
    });
  });
}
