import 'package:den/src/tui/picker.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

/// Shows [items] in a picker; the returned list gets the id of each choice.
Future<List<String>> _pump(NoctermTester tester, List<PickerItem> items) async {
  final chosen = <String>[];
  await tester.pumpComponent(Picker(title: 'things', items: items, onSelect: chosen.add, onClose: () {}));
  return chosen;
}

/// The rows under the filter line, without the space at their ends.
List<String> _rows(NoctermTester tester) => [
  for (final line in tester.terminalState.getText().split('\n').skip(2))
    if (line.trim().isNotEmpty) line.trimRight(),
];

void main() {
  final palette = builtInThemes[defaultTheme]!;

  test('a label has parts in their own colors; the filter finds text over two of them', () async {
    await testNocterm('parts', (tester) async {
      await _pump(tester, [
        PickerItem(id: 'a', label: 'plain'),
        PickerItem.parts(id: 'b', parts: [('user: ', 'info'), ('hello\nmore', null), ('!', 'bad')]),
        PickerItem.parts(id: 'c', parts: [('read a.txt', 'dim')]),
      ]);
      Object? colorOf(String text) {
        final at = tester.terminalState.findText(text).last;
        return tester.terminalState.getCellAt(at.x, at.y)!.style.color;
      }

      expect(_rows(tester), ['› plain', '  user: hello', '  read a.txt'], reason: 'only the first line');
      expect(colorOf('user:'), palette.info);
      expect(colorOf('hello'), isNot(palette.info));
      expect(colorOf('read'), palette.dim);

      await tester.enterText('user: hel');
      expect(_rows(tester), ['› user: hello']);
      expect(colorOf('user:'), palette.info, reason: 'a marked row keeps its colors');
      expect(colorOf('hello'), palette.accent);
    });
  });
}
