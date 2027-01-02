import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';

import 'keymap.dart' show Keymap;
import 'theme.dart';
import 'widgets.dart' show WidgetRow;

/// A piece of a label. The color is a name as extensions give it (see [Palette.colorOf]); null has the color of the row.
typedef LabelPart = (String text, String? color);

/// One choice of a [Picker]. The label shows its first line; [detail] shows dimmed after it. Typing filters on both.
class PickerItem {
  PickerItem({required this.id, required String label, this.detail, this.group})
    : lines = '',
      parts = [(label, null)],
      row = null;

  /// An item whose label has several colors.
  const PickerItem.parts({required this.id, required this.parts, this.detail, this.group, this.lines = ''})
    : row = null;

  /// An item that looks like the [row] of a widget, over the whole width. Typing filters on its label and its values.
  PickerItem.row({required this.id, required Map<Object?, Object?> this.row, this.group})
    : lines = '',
      parts = [('${row['label'] ?? ''}', null)],
      detail = [for (final value in (row['values'] as List?) ?? const []) (value as Map)['text']].join(' ');

  final String id;
  final List<LabelPart> parts;
  final String? detail;

  /// The fields of the row of a widget, in place of the label and the detail; null for other items.
  final Map<Object?, Object?>? row;

  /// The lines of a tree before the label. They do not show while a filter is typed, and the filter does not search them.
  final String lines;

  /// The heading over the items of this group, which stand together in the list. Null: no heading.
  final String? group;

  String get label => parts.map((part) => part.$1).join();

  /// [parts] up to the end of the first line.
  List<LabelPart> get firstLine {
    final line = <LabelPart>[];
    for (final (text, color) in parts) {
      final lines = text.split('\n');
      line.add((lines.first, color));
      if (lines.length > 1) break;
    }
    return line;
  }
}

/// A list to choose one item from: typing filters it (case-insensitive),
/// Up and Down move the mark, Enter calls [onSelect] with the marked id, and
/// Esc calls [onClose]. It takes the keys while it shows. The heading of a [PickerItem.group] is no item: the mark
/// skips it, and it does not show while a filter is typed.
class Picker extends StatefulComponent {
  const Picker({
    super.key,
    required this.title,
    required this.items,
    required this.onSelect,
    required this.onClose,
    this.keys = 'enter opens · esc closes',
    this.labelWidth,
    this.initial,
    this.current,
    this.onKey,
    this.onItemKey,
    this.confirm,
    this.refuse,
    this.deeper = const [],
    this.onMove,
    this.onMark,
    this.loading,
    this.empty = 'no match',
    this.problem,
  });

  final String title;
  final List<PickerItem> items;

  /// Items of the next level: they show after [items], and only while a filter is typed.
  final List<PickerItem> deeper;
  final void Function(String id) onSelect;
  final void Function() onClose;

  /// What Enter and Esc do, for the title line.
  final String keys;

  /// The width of the label column, for details that start right after it; null puts them at the right edge.
  final int? labelWidth;

  /// The id of the item that is marked first; null: the first one.
  final String? initial;

  /// The id of the value of now, which has a `•`. With it, every label stands two columns further right.
  final String? current;

  /// Gets the keys that the picker does not use; true when it took one.
  final bool Function(KeyboardEvent event)? onKey;

  /// As [onKey], with the id of the marked item. It gets no key while no item shows.
  final bool Function(KeyboardEvent event, String id)? onItemKey;

  /// What a key deletes at the marked item, such as `removes red`; null when the key needs no second press. It gets Enter
  /// too. The second press of the same key does it, and any other key cancels.
  final String? Function(KeyboardEvent event, String id)? confirm;

  /// Why a key can do nothing at the marked item, which shows until the next key; null when it can, or is no key of the
  /// list.
  final String? Function(KeyboardEvent event, String id)? refuse;

  /// Alt+Up and Alt+Down move the marked item by [step] in the whole list; false when it cannot go there. Null: the
  /// order is fixed.
  final bool Function(String id, int step)? onMove;

  /// Gets the id of the marked item after each key that can move the mark.
  final void Function(String id)? onMark;

  /// What the list still waits for, under its rows; null when it is complete.
  final String? loading;

  /// What shows when there are no items at all.
  final String empty;

  /// What went wrong, under the rows.
  final String? problem;

  /// Rows of items and headings that show at once.
  static const rows = 10;

  @override
  State<Picker> createState() => _PickerState();
}

class _PickerState extends State<Picker> {
  final _filter = TextEditingController();
  late var _marked = component.items.indexWhere((i) => i.id == component.initial).clamp(0, component.items.length);

  /// The key that waits for its second press, the item that it is for, and what it does there.
  ({String? key, String id, String does})? _asked;

  /// Why the last key did nothing; see [Picker.refuse].
  String? _refusal;

  List<PickerItem> get _shown => _shownOf(component);

  List<PickerItem> _shownOf(Picker picker) {
    final words = _filter.text.toLowerCase().split(' ').where((w) => w.isNotEmpty);
    return [
      for (final item in [...picker.items, if (words.isNotEmpty) ...picker.deeper])
        if (words.every('${item.label} ${item.detail ?? ''}'.toLowerCase().contains)) item,
    ];
  }

  /// The mark stays on its item, wherever the new list has it.
  @override
  void didUpdateComponent(Picker old) {
    super.didUpdateComponent(old);
    final before = _shownOf(old);
    if (before.isEmpty) return;
    final id = before[_marked.clamp(0, before.length - 1)].id;
    final now = _shown.indexWhere((item) => item.id == id);
    if (now >= 0) _marked = now;
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  void _mark(int at) {
    final shown = _shown;
    setState(() => _marked = at.clamp(0, max(0, shown.length - 1)));
    if (shown.isNotEmpty) component.onMark?.call(shown[_marked].id);
  }

  /// Whether [event] only asks for a second press, or cancels the first one.
  bool _takenByConfirm(KeyboardEvent event, List<PickerItem> shown) {
    final before = _asked;
    final id = shown.isEmpty ? null : shown[_marked.clamp(0, shown.length - 1)].id;
    final does = id == null ? null : component.confirm?.call(event, id);
    final now = does == null ? null : (key: Keymap.nameOf(event), id: id!, does: does);
    if (before == null && now == null) return false;
    setState(() => _asked = before == null ? now : null);
    return now == null || now != before;
  }

  bool _onKey(KeyboardEvent event) {
    final shown = _shown;
    if (_refusal != null) setState(() => _refusal = null);
    if (_takenByConfirm(event, shown)) return true;
    if (shown.isNotEmpty) {
      final refusal = component.refuse?.call(event, shown[_marked.clamp(0, shown.length - 1)].id);
      if (refusal != null) {
        setState(() => _refusal = refusal);
        return true;
      }
    }
    if (component.onMove case final move? when event.isAltPressed) {
      final step = switch (event.logicalKey) {
        LogicalKey.arrowUp => -1,
        LogicalKey.arrowDown => 1,
        _ => 0,
      };
      final next = _marked + step;
      // In a filtered list the neighbours are not those of the whole list.
      if (step != 0 && _filter.text.isEmpty && next >= 0 && next < shown.length) {
        // The mark follows its item in the list that this gives.
        move(shown[_marked].id, step);
      }
      if (step != 0) return true;
    }
    switch (event.logicalKey) {
      case LogicalKey.escape:
        component.onClose();
      case LogicalKey.enter:
        if (shown.isNotEmpty) component.onSelect(shown[_marked.clamp(0, shown.length - 1)].id);
      case LogicalKey.arrowUp:
        _mark(_marked - 1);
      case LogicalKey.arrowDown:
        _mark(_marked + 1);
      default:
        if (component.onKey?.call(event) ?? false) return true;
        if (shown.isNotEmpty) {
          final id = shown[_marked.clamp(0, shown.length - 1)].id;
          if (component.onItemKey?.call(event, id) ?? false) return true;
        }
        final page = switch (event.logicalKey) {
          LogicalKey.pageUp => -Picker.rows,
          LogicalKey.pageDown => Picker.rows,
          _ => 0,
        };
        if (page == 0) return false;
        _mark(_marked + page);
    }
    return true;
  }

  /// The sign of the mark, the `•` and the label of [item], filled up to the label column. Text with no color of its own, and
  /// dim text, has the accent color in the [marked] row.
  List<TextSpan> _label(PickerItem item, Palette palette, {required bool marked}) {
    final line = [if (_filter.text.isEmpty) (item.lines, null), ...item.firstLine];
    final width = line.fold(0, (width, part) => width + part.$1.length);
    final rowColor = marked ? palette.accent : null;
    return [
      for (final (text, color) in [
        (marked ? '› ' : '  ', null),
        if (component.current case final current?) (item.id == current ? '• ' : '  ', null),
        ...line,
        (' ' * max(0, (component.labelWidth ?? 0) - width), null),
      ])
        TextSpan(
          text: text,
          style: TextStyle(color: marked && color == 'dim' ? rowColor : palette.colorOf(color) ?? rowColor),
        ),
    ];
  }

  Component _heading(String group) => Text(
    group,
    style: TextStyle(color: Palette.of(context).dim, fontWeight: FontWeight.bold),
    maxLines: 1,
  );

  Component _row(PickerItem item, {required bool marked}) {
    final palette = Palette.of(context);
    final grey = TextStyle(color: palette.dim);
    if (item.row case final row?) {
      final color = marked ? palette.accent : null;
      return Row(
        children: [
          Text(marked ? '› ' : '  ', style: TextStyle(color: color)),
          Expanded(
            child: LayoutBuilder(
              builder: (_, space) => WidgetRow(row: row, width: space.maxWidth.toInt(), labelColor: color),
            ),
          ),
        ],
      );
    }
    final besideLabel = component.labelWidth != null;
    return Row(
      children: [
        Expanded(
          child: RichText(
            maxLines: 1,
            text: TextSpan(
              children: [
                ..._label(item, palette, marked: marked),
                if (besideLabel) TextSpan(text: '  ${item.detail ?? ''}', style: grey),
              ],
            ),
          ),
        ),
        if (!besideLabel && item.detail != null) Text(' ${item.detail}', style: grey),
      ],
    );
  }

  @override
  Component build(BuildContext context) {
    final shown = _shown;
    final marked = shown.isEmpty ? -1 : _marked.clamp(0, shown.length - 1);
    // Only the rows that show are built: a tree can have thousands.
    final rows = <Component Function()>[];
    var markedRow = -1;
    String? group;
    for (final (i, item) in shown.indexed) {
      if (_filter.text.isEmpty && item.group != group) {
        group = item.group;
        if (item.group case final group?) rows.add(() => _heading(group));
      }
      if (i == marked) markedRow = rows.length;
      rows.add(() => _row(item, marked: i == marked));
    }
    // The marked row stays in the window of rows that show.
    final first = (markedRow - Picker.rows + 1).clamp(0, rows.length);
    final grey = TextStyle(color: Palette.of(context).dim);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${component.title} · type to filter · ${component.keys}', style: grey),
        Row(
          children: [
            Text('/ ', style: TextStyle(color: Palette.of(context).accent)),
            Expanded(
              child: TextField(
                controller: _filter,
                focused: true,
                maxLines: 1,
                onChanged: (_) => _mark(0),
                onKeyEvent: _onKey,
              ),
            ),
          ],
        ),
        if (shown.isEmpty && component.loading == null)
          Text('  ${component.items.isEmpty ? component.empty : 'no match'}', style: grey),
        for (final row in rows.skip(first).take(Picker.rows)) row(),
        if (component.loading case final loading?) Text('  loading $loading …', style: grey, maxLines: 1),
        if (_asked case (:final key, id: _, :final does)?)
          Text(
            '  $key again $does · any other key cancels',
            style: TextStyle(color: Palette.of(context).warning),
            maxLines: 1,
          ),
        if (_refusal case final refusal?) Text('  $refusal', style: TextStyle(color: Palette.of(context).warning)),
        if (component.problem case final problem?) Text('  $problem', style: TextStyle(color: Palette.of(context).bad)),
      ],
    );
  }
}

/// A line to type a value into: Enter calls [onSubmit], Esc calls [onClose].
/// [check] gives what is wrong with the text, which then stays open.
class LineInput extends StatefulComponent {
  const LineInput({
    super.key,
    required this.title,
    required this.text,
    required this.check,
    required this.onSubmit,
    required this.onClose,
    this.hidden = false,
  });

  /// Whether the line shows dots in place of its text.
  final bool hidden;

  final String title;
  final String text;
  final String? Function(String text) check;
  final void Function(String text) onSubmit;
  final void Function() onClose;

  @override
  State<LineInput> createState() => _LineInputState();
}

class _LineInputState extends State<LineInput> {
  late final _line = TextEditingController(text: component.text);
  String? _problem;

  @override
  void dispose() {
    _line.dispose();
    super.dispose();
  }

  bool _onKey(KeyboardEvent event) {
    switch (event.logicalKey) {
      case LogicalKey.escape:
        component.onClose();
      case LogicalKey.enter:
        final text = _line.text.trim();
        final problem = component.check(text);
        problem == null ? component.onSubmit(text) : setState(() => _problem = problem);
      default:
        return false;
    }
    return true;
  }

  @override
  Component build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('${component.title} · enter takes it · esc goes back', style: TextStyle(color: Palette.of(context).dim)),
      Row(
        children: [
          Text('› ', style: TextStyle(color: Palette.of(context).accent)),
          Expanded(
            child: TextField(
              controller: _line,
              focused: true,
              maxLines: 1,
              obscureText: component.hidden,
              onKeyEvent: _onKey,
            ),
          ),
        ],
      ),
      if (_problem case final problem?) Text('  $problem', style: TextStyle(color: Palette.of(context).bad)),
    ],
  );
}

/// Waits for one key press and gives it to [onKey]. Esc calls [onClose].
class KeyInput extends StatelessComponent {
  const KeyInput({super.key, required this.title, required this.onKey, required this.onClose});

  final String title;
  final void Function(KeyboardEvent event) onKey;
  final void Function() onClose;

  @override
  Component build(BuildContext context) => Focusable(
    focused: true,
    onKeyEvent: (event) {
      event.logicalKey == LogicalKey.escape ? onClose() : onKey(event);
      return true;
    },
    child: Row(
      children: [
        Expanded(
          child: Text(title, style: TextStyle(color: Palette.of(context).dim)),
        ),
      ],
    ),
  );
}
