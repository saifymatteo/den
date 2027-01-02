import 'package:den/src/tui/picker.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart';
import 'package:test/test.dart';

/// Shows [items] in a picker; the returned list gets the id of each choice.
Future<List<String>> _pump(NoctermTester tester, List<PickerItem> items) async {
  final chosen = <String>[];
  await tester.pumpComponent(Picker(title: 'things', items: items, onSelect: chosen.add, onClose: () {}));
  return chosen;
}

/// Builds again when its `setState` runs, as the TUI does.
class _Stateful extends StatefulComponent {
  const _Stateful(this.builder);
  final Component Function(void Function(void Function()) setState) builder;

  @override
  State<_Stateful> createState() => _StatefulState();
}

class _StatefulState extends State<_Stateful> {
  @override
  Component build(BuildContext context) => component.builder(setState);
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

  test('headings stand over the items of a group; the mark skips them, and a filter hides them', () async {
    await testNocterm('headings', (tester) async {
      final chosen = await _pump(tester, [
        PickerItem(id: 'loose', label: 'loose'),
        PickerItem(id: 'a', label: 'apple', group: 'Fruit'),
        PickerItem(id: 'b', label: 'banana', group: 'Fruit'),
        PickerItem(id: 'c', label: 'carrot', group: 'Roots'),
      ]);
      expect(_rows(tester), ['› loose', 'Fruit', '  apple', '  banana', 'Roots', '  carrot']);
      for (final id in ['a', 'b', 'c']) {
        await tester.sendArrowDown();
        await tester.sendEnter();
        expect(chosen.last, id);
      }

      await tester.enterText('r');
      expect(_rows(tester), ['› carrot']);
      await tester.sendBackspace();
      await tester.enterText('roots');
      expect(_rows(tester), ['  no match'], reason: 'a heading is no text to find');
    });
  });

  test('the mark stays on its item when the items change, also with a filter', () async {
    await testNocterm('new items', (tester) async {
      var ids = ['a', 'b', 'c'];
      late void Function(void Function()) update;
      await tester.pumpComponent(
        _Stateful((setState) {
          update = setState;
          return Picker(
            title: 'things',
            items: [for (final id in ids) PickerItem(id: id, label: 'item $id')],
            onSelect: (_) {},
            onClose: () {},
          );
        }),
      );
      Future<List<String>> change(List<String> next) async {
        update(() => ids = next);
        await tester.pump();
        return _rows(tester);
      }

      await tester.sendArrowDown();
      expect(await change(['new', 'a', 'b', 'c']), ['  item new', '  item a', '› item b', '  item c']);
      expect(await change(['b', 'new', 'a', 'c']), contains('› item b'));
      expect(await change(['new', 'a', 'c']), contains('› item new'), reason: 'its item is gone, so it stays in place');

      await tester.enterText('item');
      await tester.sendArrowDown();
      expect(await change(['c', 'new', 'a']), ['  item c', '  item new', '› item a']);
    });
  });

  test('a long list with headings keeps the marked item on the screen, in the same number of rows', () async {
    await testNocterm('long list', (tester) async {
      await _pump(tester, [
        for (var i = 0; i < 24; i++) PickerItem(id: '$i', label: 'item $i', group: 'Group ${i ~/ 4}'),
      ]);
      expect(_rows(tester), hasLength(Picker.rows));
      for (var i = 1; i < 24; i++) {
        await tester.sendArrowDown();
        expect(_rows(tester), allOf(hasLength(Picker.rows), contains('› item $i')));
      }
      for (var i = 22; i >= 0; i--) {
        await tester.sendArrowUp();
        expect(_rows(tester), contains('› item $i'));
      }
      expect(_rows(tester).first, 'Group 0');
    });
  });
}
