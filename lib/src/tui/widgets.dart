import 'dart:async';
import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';

import '../core/widgets.dart' show WidgetPlace, widgetPlaces;
import 'items.dart';
import 'line.dart';
import 'motion.dart';
import 'scroll_thumb.dart';
import 'theme.dart';

/// From this width on the sidebar shows; the transcript keeps 80 columns next to it.
const wideScreen = 80 + sidebarWidth;

/// The columns of the sidebar, with the line at its left.
const sidebarWidth = 40;

/// From this height on the sidebar has room for a picture.
const pictureHeight = 26;

/// The most rows of the panel that the summary row opens.
const maxPanelHeight = 14;

/// The widgets of the extensions, and where the user wants them.
class WidgetBoard {
  /// By `<extension>/<id>`.
  final widgets = <String, Map<String, Object?>>{};

  /// The order and visibility that the user chose.
  List<WidgetPlace> places = const [];

  /// The widgets of which only the title shows.
  final folded = <String>{};

  /// Takes the widgets of a `session` message in place of the old ones.
  void start(Map<String, Object?> info) {
    widgets
      ..clear()
      ..addAll({
        for (final MapEntry(:key, :value) in ((info['widgets'] as Map?) ?? {}).entries)
          '$key': (value as Map).cast<String, Object?>(),
      });
    places = widgetPlaces(info['widget_places']);
  }

  void receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'widget':
        final widget = (m['widget'] as Map?)?.cast<String, Object?>();
        widget == null ? widgets.remove(m['id']) : widgets['${m['id']}'] = widget;
      case 'widget_places':
        places = widgetPlaces(m['places']);
    }
  }

  void fold(String id) {
    if (!folded.remove(id)) folded.add(id);
  }
}

/// The [info], and under a line the [statuses], which always show: the sidebar of a wide screen, or the panel of a
/// narrow one. It has no background, because the terminal can have a color or a picture of its own.
class ItemParts extends StatelessComponent {
  const ItemParts({super.key, required this.info, required this.statuses, required this.height, required this.fill});

  final ItemList info;
  final ItemList statuses;

  /// The rows that it can take. The statuses take at most a third of them.
  final double height;

  /// Whether it takes all of [height], as the sidebar does, or only what the items need.
  final bool fill;

  @override
  Component build(BuildContext context) => Column(
    mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      fill ? Expanded(child: info) : Flexible(child: info),
      if (statuses.items.isNotEmpty) ...[
        if (fill || info.items.isNotEmpty) Divider(color: Palette.of(context).line),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: max(1, height ~/ 3).toDouble()),
          child: statuses,
        ),
      ],
    ],
  );
}

/// The [items] in [columns] of a part of the screen that is [width] wide. A click on a title calls [onFold]
/// with the id; only the title of a widget in [folded] shows.
class ItemList extends StatefulComponent {
  const ItemList({
    super.key,
    required this.items,
    required this.width,
    required this.folded,
    required this.onFold,
    this.columns = 1,
  });

  final List<ScreenItem> items;
  final int width;
  final int columns;
  final Set<String> folded;
  final void Function(String id) onFold;

  @override
  State<ItemList> createState() => _ItemListState();
}

class _ItemListState extends State<ItemList> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final ItemList(:items, :columns) = component;
    // The last column of the screen is for the thumb.
    final columnWidth = (component.width - 1) ~/ columns;
    // One blank column at the left, and one more between two columns.
    final blockWidth = columnWidth - (columns > 1 ? 2 : 1);
    final list = SingleChildScrollView(
      controller: _scroll,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final column in _spread(items, columns, blockWidth))
            SizedBox(
              width: columnWidth.toDouble(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in column)
                    switch ((item.picture, item.widget)) {
                      (final picture?, _) => Padding(
                        padding: const EdgeInsets.only(left: 1, bottom: 1),
                        child: picture,
                      ),
                      (_, final widget?) => _block(item.id, widget, blockWidth, palette),
                      _ => _text(item),
                    },
                ],
              ),
            ),
        ],
      ),
    );
    return ScrollThumb(controller: _scroll, child: list);
  }

  /// The [items] in [columns]: each goes to the column that is the shortest so far, so a high one leaves no gap
  /// beside it.
  List<List<ScreenItem>> _spread(List<ScreenItem> items, int columns, int blockWidth) {
    final spread = [for (var i = 0; i < columns; i++) <ScreenItem>[]];
    final heights = List.filled(columns, 0);
    for (final item in items) {
      final shortest = heights.indexOf(heights.reduce(min));
      spread[shortest].add(item);
      heights[shortest] += switch (item.widget) {
        null => (textWidth(item.detail) / blockWidth).ceil(),
        // The title and the blank line.
        _ when component.folded.contains(item.id) => 2,
        final widget => 2 + (widget['rows'] as List).length,
      };
    }
    return spread;
  }

  /// The whole text of a status item.
  Component _text(ScreenItem item) => Padding(
    padding: const EdgeInsets.only(left: 1, right: 1),
    child: RichText(
      text: TextSpan(text: item.detail, style: item.short.first.$2),
    ),
  );

  /// The title with the count, the rows, and a blank line.
  Component _block(String id, Map<String, Object?> widget, int width, Palette palette) {
    final isFolded = component.folded.contains(id);
    final title = [('${isFolded ? '▸ ' : ''}${widget['title']}', const TextStyle(fontWeight: FontWeight.bold))];
    final count = [
      if (widget['count'] case final String count)
        (count, TextStyle(color: palette.colorOf(widget['color']) ?? palette.dim)),
    ];
    return Padding(
      padding: const EdgeInsets.only(left: 1, bottom: 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => component.onFold(id),
            child: partLine(width, title, count),
          ),
          if (!isFolded)
            for (final row in (widget['rows'] as List).cast<Map<Object?, Object?>>()) WidgetRow(row: row, width: width),
        ],
      ),
    );
  }
}

/// The line under the input of a screen without a sidebar: the first item at the left, the others at the right end, and
/// a sign that shows whether the panel is [open]. [items] must have one.
class ItemLine extends StatelessComponent {
  const ItemLine({super.key, required this.items, required this.width, required this.open, required this.onTap});

  final List<ScreenItem> items;
  final int width;
  final bool open;
  final void Function() onTap;

  static const _gap = '   ';

  @override
  Component build(BuildContext context) {
    final fitting = _fitting(width - ' '.length - _gap.length - '▾ '.length);
    final [first, ...others] = fitting;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Slide(
        value: fitting.map((i) => i.share).nonNulls.firstOrNull ?? 0,
        builder: (context, share) => partLine(
          width,
          [(' ', null), ..._parts(first, share)],
          [
            for (final item in others) ...[..._parts(item, share), (_gap, null)],
            (open ? '▴ ' : '▾ ', TextStyle(color: Palette.of(context).dim)),
          ],
        ),
      ),
    );
  }

  /// The short text of [item], with its bar at [share].
  static List<LinePart> _parts(ScreenItem item, double share) => switch (item.short) {
    [final name, (_, final style), final value] when item.share != null => [name, (meterBar(share), style), value],
    final parts => parts,
  };

  /// The items that fit into [room] columns, in their order: those that tell of a problem before the others, and
  /// then up to the first one that does not fit. The most important one is always there, and the line cuts it.
  List<ScreenItem> _fitting(int room) {
    final chosen = <ScreenItem>{};
    for (final item in [...items.where((i) => i.urgent), ...items.where((i) => !i.urgent)]) {
      final needed = widthOf(item.short) + (chosen.isEmpty ? 0 : _gap.length);
      if (needed > room && chosen.isNotEmpty) break;
      room -= needed;
      chosen.add(item);
    }
    return items.where(chosen.contains).toList();
  }
}

/// One row of a widget, or of the list of a command. With `since` it counts the time itself, so a second rebuilds only this row.
class WidgetRow extends StatefulComponent {
  const WidgetRow({super.key, required this.row, required this.width, this.labelColor});

  final Map<Object?, Object?> row;
  final int width;

  /// Null: the color of the terminal.
  final Color? labelColor;

  @override
  State<WidgetRow> createState() => _WidgetRowState();
}

class _WidgetRowState extends State<WidgetRow> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateComponent(WidgetRow old) {
    super.didUpdateComponent(old);
    _follow();
  }

  void _follow() {
    if (component.row['since'] == null) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final grey = TextStyle(color: palette.dim);
    final (row, width) = (component.row, component.width);
    final color = palette.colorOf(row['color']);
    final right = <LinePart>[
      for (final (i, value) in ((row['values'] as List?) ?? const []).cast<Map>().indexed)
        ('${i > 0 ? ' ' : ''}${value['text']}', TextStyle(color: palette.colorOf(value['color']) ?? palette.dim)),
    ];
    if (row['since'] case final int since) {
      final passed = Duration(milliseconds: max(0, DateTime.now().millisecondsSinceEpoch - since));
      right.add(('${right.isEmpty ? '' : ' '}${passedTime(passed)}', grey));
    }
    if (row['bar'] case final num share) {
      final cells = max(0, width - widthOf(right) - (right.isEmpty ? 0 : 1));
      return Slide(
        value: share.toDouble(),
        builder: (context, shown) {
          final full = (shown * cells).round();
          return partLine(width, [
            ('━' * full, TextStyle(color: color)),
            ('━' * (cells - full), TextStyle(color: palette.line)),
          ], right);
        },
      );
    }
    return partLine(
      width,
      [
        if (row['mark'] case final String mark) ('$mark ', TextStyle(color: color)),
        ('${row['label'] ?? ''}', TextStyle(color: component.labelColor)),
      ],
      right,
      keepEnd: row['cut'] == 'start',
    );
  }
}

/// `31s`, `2m04s` or `1h05m`.
String passedTime(Duration time) {
  String two(int n) => '${n % 60}'.padLeft(2, '0');
  if (time.inHours > 0) return '${time.inHours}h${two(time.inMinutes)}m';
  return time.inMinutes > 0 ? '${time.inMinutes}m${two(time.inSeconds)}s' : '${time.inSeconds}s';
}

/// The height of the panel on a screen of [height] rows: the transcript keeps at least half.
int panelHeight(double height) => min(maxPanelHeight, max(3, height ~/ 2));
