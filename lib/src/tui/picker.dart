import 'package:nocterm/nocterm.dart';

/// One choice of a [Picker]. [label] shows its first line; [detail] shows
/// dimmed after it. Typing filters on both.
typedef PickerItem = ({String id, String label, String? detail});

/// A list to choose one item from: typing filters it (case-insensitive),
/// Up and Down move the mark, Enter calls [onSelect] with the marked id, and
/// Esc calls [onClose]. It takes the keys while it shows.
class Picker extends StatefulComponent {
  const Picker({
    super.key,
    required this.title,
    required this.items,
    required this.onSelect,
    required this.onClose,
    this.keys = 'enter opens · esc closes',
    this.labelWidth,
  });

  final String title;
  final List<PickerItem> items;
  final void Function(String id) onSelect;
  final void Function() onClose;

  /// What Enter and Esc do, for the title line.
  final String keys;

  /// The width of the label column, for details that start right after it; null puts them at the right edge.
  final int? labelWidth;

  /// Rows of items that show at once.
  static const rows = 10;

  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> {
  final _filter = TextEditingController();
  var _marked = 0;

  List<PickerItem> get _shown {
    final words = _filter.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    return [
      for (final item in component.items)
        if (words.every('${item.label} ${item.detail ?? ''}'.toLowerCase().contains)) item,
    ];
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  bool _onKey(KeyboardEvent event) {
    final shown = _shown;
    switch (event.logicalKey) {
      case LogicalKey.escape:
        component.onClose();
      case LogicalKey.enter:
        if (shown.isNotEmpty) component.onSelect(shown[_marked.clamp(0, shown.length - 1)].id);
      case LogicalKey.arrowUp:
        setState(() => _marked = (_marked - 1).clamp(0, shown.length - 1));
      case LogicalKey.arrowDown:
        setState(() => _marked = (_marked + 1).clamp(0, shown.length - 1));
      default:
        return false;
    }
    return true;
  }

  @override
  Component build(BuildContext context) {
    final shown = _shown;
    final marked = shown.isEmpty ? -1 : _marked.clamp(0, shown.length - 1);
    // The marked row stays in the window of rows that show.
    final first = (marked - Picker.rows + 1).clamp(0, shown.length);
    final grey = TextStyle(color: Colors.grey);
    final labelWidth = component.labelWidth;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${component.title} · type to filter · ${component.keys}', style: grey),
        Row(
          children: [
            Text('/ ', style: TextStyle(color: Colors.green)),
            Expanded(
              child: TextField(
                controller: _filter,
                focused: true,
                maxLines: 1,
                onChanged: (_) => setState(() => _marked = 0),
                onKeyEvent: _onKey,
              ),
            ),
          ],
        ),
        if (shown.isEmpty) Text('  no match', style: grey),
        for (final (i, item) in shown.indexed.skip(first).take(Picker.rows))
          Row(
            children: [
              Expanded(
                child: RichText(
                  maxLines: 1,
                  text: TextSpan(
                    children: [
                      TextSpan(
                        text: '${i == marked ? '› ' : '  '}${item.label.split('\n').first.padRight(labelWidth ?? 0)}',
                        style: TextStyle(color: i == marked ? Colors.cyan : null),
                      ),
                      if (labelWidth != null) TextSpan(text: '  ${item.detail ?? ''}', style: grey),
                    ],
                  ),
                ),
              ),
              if (labelWidth == null && item.detail != null) Text(' ${item.detail}', style: grey),
            ],
          ),
      ],
    );
  }
}
