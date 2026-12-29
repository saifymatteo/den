import 'dart:async';
import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';
// Nocterm does not export how wide a text is on the screen.
// ignore: implementation_imports
import 'package:nocterm/src/utils/unicode_width.dart';

import '../core/widgets.dart' show WidgetPlace, widgetPlaces;
import 'status.dart';
import 'theme.dart';

/// From this width on the sidebar shows; the transcript keeps 80 columns next to it.
const wideScreen = 80 + sidebarWidth;

/// The columns of the sidebar, with the line at its left.
const sidebarWidth = 40;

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

  /// The widgets that show, in the order of the user. A widget that the user never placed comes after the others.
  List<({String id, Map<String, Object?> widget})> get shown => [
    for (final place in allPlaces)
      if (widgets[place.id] case final widget? when place.visible && _rows(widget).isNotEmpty)
        (id: place.id, widget: widget),
  ];

  /// The places of the user, then one for each widget without a place.
  List<WidgetPlace> get allPlaces => [
    ...places,
    for (final id in widgets.keys)
      if (!places.any((place) => place.id == id)) (id: id, visible: true),
  ];
}

List<Map<Object?, Object?>> _rows(Map<String, Object?> widget) =>
    (widget['rows'] as List).cast<Map<Object?, Object?>>();

/// The column at the right of a wide screen, [sidebarWidth] - 1 wide: the session and its model at the top, the
/// [widgets], and at the bottom the status items that no widget replaces. It has no background, because the
/// terminal can have a color or a picture of its own.
class Sidebar extends StatelessComponent {
  const Sidebar({
    super.key,
    required this.session,
    required this.home,
    required this.widgets,
    required this.status,
    required this.meter,
    required this.replaced,
  });

  final Map<String, Object?> session;

  /// The home directory, which shows as `~`; null shows full paths.
  final String? home;
  final WidgetList widgets;
  final StatusItems status;
  final Map<String, Object?>? meter;
  final Set<Object?> replaced;

  static const _bold = TextStyle(fontWeight: FontWeight.bold);

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final grey = TextStyle(color: palette.dim);
    const width = sidebarWidth - 3;
    final (provider, model, level) = (session['provider'], session['model'], session['level']);
    final levels = (session['levels'] as List?) ?? const [];
    final at = levels.indexOf(level);
    final chips = [
      ...status.chips('left', replaced, palette),
      ...status.chips('right', replaced, palette),
      if (!replaced.contains('meter')) ?meterChip(meter, palette),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 1, right: 1, bottom: 1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _line(width, [('${session['name'] ?? 'new session'}', _bold)], const []),
              _line(width, [(tilde('${session['cwd']}', home), grey)], const [], keepEnd: true),
              if (session['branch'] case final branch?) _line(width, [('on $branch', grey)], const []),
              const Text(''),
              _line(
                width,
                [('${model ?? provider ?? 'no model'}', _bold)],
                [
                  if (at >= 0) (_gauge(at, levels.length - 1), TextStyle(color: palette.accent)),
                  if (level != null) (' $level', grey),
                ],
              ),
              if (model != null) _line(width, [('$provider', grey)], const []),
            ],
          ),
        ),
        Expanded(child: widgets),
        if (chips.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 1, right: 1, top: 1),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final chip in chips) RichText(text: TextSpan(children: [chip])),
              ],
            ),
          ),
      ],
    );
  }

  /// The thinking level as signs: `▰▰▰▱▱`.
  static String _gauge(int level, int most) => '▰' * level + '▱' * (most - level);
}

/// The widgets in [columns] of a part of the screen that is [width] wide. A click on a title calls [onFold]
/// with the id; only the title of a widget in [folded] shows.
class WidgetList extends StatelessComponent {
  const WidgetList({
    super.key,
    required this.widgets,
    required this.width,
    required this.folded,
    required this.onFold,
    this.columns = 1,
  });

  final List<({String id, Map<String, Object?> widget})> widgets;
  final int width;
  final int columns;
  final Set<String> folded;
  final void Function(String id) onFold;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final columnWidth = width ~/ columns;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var first = 0; first < widgets.length; first += columns)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final item in widgets.skip(first).take(columns))
                  SizedBox(
                    width: columnWidth.toDouble(),
                    child: _block(item.id, item.widget, columnWidth - 2, palette),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// The title with the count, the rows, and a blank line.
  Component _block(String id, Map<String, Object?> widget, int width, Palette palette) {
    final isFolded = folded.contains(id);
    final title = [('${isFolded ? '▸ ' : ''}${widget['title']}', const TextStyle(fontWeight: FontWeight.bold))];
    final count = [
      if (widget['count'] case final String count)
        (count, TextStyle(color: palette.colorOf(widget['color']) ?? palette.dim)),
    ];
    return Padding(
      padding: const EdgeInsets.only(left: 1, right: 1, bottom: 1),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => onFold(id), child: _line(width, title, count)),
          if (!isFolded)
            for (final row in _rows(widget)) _WidgetRow(row: row, width: width),
        ],
      ),
    );
  }
}

/// The row of a narrow screen: the summary of each widget, as many as fit, and a sign that shows whether the
/// panel is [open].
class SummaryRow extends StatelessComponent {
  const SummaryRow({super.key, required this.widgets, required this.width, required this.open, required this.onTap});

  final List<({String id, Map<String, Object?> widget})> widgets;
  final int width;
  final bool open;
  final void Function() onTap;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final grey = TextStyle(color: palette.dim);
    final parts = <_Part>[(' ', null)];
    final room = width - ' … ▾ '.length;
    for (final (id: _, :widget) in widgets) {
      final text = '${widget['summary'] ?? [widget['title'], ?widget['count']].join(' ')}';
      final separator = parts.length == 1 ? '' : ' · ';
      if (parts.length > 1 && _width(parts) + _textWidth(separator + text) > room) {
        parts.add((' …', grey));
        break;
      }
      parts
        ..add((separator, grey))
        ..add((text, TextStyle(color: palette.colorOf(widget['color']) ?? palette.dim)));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: _line(width, parts, [(open ? '▴ ' : '▾ ', grey)]),
    );
  }
}

/// One row of a widget. With `since` it counts the time itself, so a second rebuilds only this row.
class _WidgetRow extends StatefulComponent {
  const _WidgetRow({required this.row, required this.width});

  final Map<Object?, Object?> row;
  final int width;

  @override
  State<_WidgetRow> createState() => _WidgetRowState();
}

class _WidgetRowState extends State<_WidgetRow> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateComponent(_WidgetRow old) {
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
    final right = <_Part>[
      for (final (i, value) in ((row['values'] as List?) ?? const []).cast<Map>().indexed)
        ('${i > 0 ? ' ' : ''}${value['text']}', TextStyle(color: palette.colorOf(value['color']) ?? palette.dim)),
    ];
    if (row['since'] case final int since) {
      final passed = Duration(milliseconds: max(0, DateTime.now().millisecondsSinceEpoch - since));
      right.add(('${right.isEmpty ? '' : ' '}${passedTime(passed)}', grey));
    }
    if (row['bar'] case final num share) {
      final cells = max(0, width - _width(right) - (right.isEmpty ? 0 : 1));
      final full = (share * cells).round();
      return _line(width, [
        ('━' * full, TextStyle(color: color)),
        ('━' * (cells - full), TextStyle(color: palette.line)),
      ], right);
    }
    return _line(
      width,
      [if (row['mark'] case final String mark) ('$mark ', TextStyle(color: color)), ('${row['label'] ?? ''}', null)],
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

/// A piece of a line.
typedef _Part = (String text, TextStyle? style);

/// One line of [width] columns: [left], then [right] at its end. The last part of [left] is cut when both do
/// not fit, at its start with [keepEnd]; [right] is cut only when it is wider than the line.
Component _line(int width, List<_Part> left, List<_Part> right, {bool keepEnd = false}) {
  final end = _width(right) > width ? [(_cut(right.map((p) => p.$1).join(), width), right.first.$2)] : right;
  final room = width - _width(end) - (end.isEmpty ? 0 : 1);
  final before = _width(left.sublist(0, left.length - 1));
  final (text, style) = left.last;
  // With no room for the last part, nothing at the left shows.
  final start = room > before
      ? [...left.take(left.length - 1), (_cut(text, room - before, keepEnd: keepEnd), style)]
      : <_Part>[];
  final gap = max(0, width - _width(start) - _width(end));
  return RichText(
    maxLines: 1,
    softWrap: false,
    text: TextSpan(
      children: [
        for (final (text, style) in [...start, (' ' * gap, null), ...end]) TextSpan(text: text, style: style),
      ],
    ),
  );
}

int _textWidth(String text) => UnicodeWidth.stringWidth(text);
int _width(List<_Part> parts) => parts.fold(0, (sum, part) => sum + _textWidth(part.$1));

/// [text] in at most [width] columns, with `…` where it is cut.
String _cut(String text, int width, {bool keepEnd = false}) {
  if (_textWidth(text) <= width) return text;
  if (width <= 0) return '';
  final signs = text.runes.map(String.fromCharCode).toList();
  var (kept, used) = ('', 1);
  for (final sign in keepEnd ? signs.reversed : signs) {
    used += _textWidth(sign);
    if (used > width) break;
    kept = keepEnd ? '$sign$kept' : '$kept$sign';
  }
  return keepEnd ? '…$kept' : '$kept…';
}

/// The height of the panel on a screen of [height] rows: the transcript keeps at least half.
int panelHeight(double height) => min(maxPanelHeight, max(3, height ~/ 2));
