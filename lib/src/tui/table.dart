import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';
// Nocterm does not export how wide a text is on the screen.
// ignore: implementation_imports
import 'package:nocterm/src/utils/unicode_width.dart';

import 'copy_button.dart';
import 'theme.dart';

/// The cells of a row.
typedef TableCells = List<List<InlineSpan>>;

/// A table in a grid. On a narrow screen the widest columns shrink and their cells wrap; then a line stands
/// between the rows too. The lines are no text, so a drag copies only the cells. The copy buttons stand in the
/// border at the top.
class TableView extends StatelessComponent {
  const TableView({
    super.key,
    required this.header,
    required this.rows,
    required this.aligns,
    this.actions = const [],
    this.onCopy,
  });

  final TableCells header;
  final List<TableCells> rows;
  final List<TextAlign> aligns;
  final List<CopyAction> actions;

  /// Null: no buttons.
  final void Function(String text)? onCopy;

  @override
  Component build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final color = Palette.of(context).line;
      // From border to border: the ends reach into the border, where Nocterm draws a tee.
      final line = Divider(color: color, indent: -1, endIndent: -1);
      final count = header.length;
      final natural = [
        for (var i = 0; i < count; i++)
          [header, ...rows].map((row) => i < row.length ? _widthOf(row[i]) : 0).reduce(max),
      ];
      // Each column has a space at both sides and a line after it, and the first one also a line before it.
      final lines = 3 * count + 1;
      final room = constraints.maxWidth.toInt() - lines;
      final widths = columnWidths(natural, room);
      final wraps = [for (final (i, width) in widths.indexed) width < natural[i]].contains(true);
      int sum() => widths.fold(0, (sum, width) => sum + width);
      // The buttons and a corner at both sides. A smaller table gets a wider last column.
      final buttons = CopyLine.widthOf([for (final action in actions) action.label]) + 2;
      final missing = min(room, buttons - lines) - sum();
      if (onCopy != null && missing > 0) widths.last += missing;
      final total = sum() + lines;
      return Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: total.toDouble(),
          child: Stack(
            children: [
              Container(
                decoration: BoxDecoration(
                  border: BoxBorder.all(color: color, style: BoxBorderStyle.rounded),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _row(header, widths, const TextStyle(fontWeight: FontWeight.bold)),
                    line,
                    for (final (i, row) in rows.indexed) ...[if (wraps && i > 0) line, _row(row, widths, null)],
                  ],
                ),
              ),
              for (var i = 1; i < count; i++)
                Positioned(
                  left: widths.take(i).fold(0, (sum, width) => sum + width + 3).toDouble(),
                  top: 1,
                  bottom: 1,
                  child: VerticalDivider(color: color, indent: -1, endIndent: -1),
                ),
              if (onCopy case final onCopy? when total >= buttons)
                Positioned(
                  top: 0,
                  right: 1,
                  child: CopyLine(actions: actions, onCopy: onCopy),
                ),
            ],
          ),
        ),
      );
    },
  );

  Component _row(TableCells row, List<int> widths, TextStyle? style) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final (i, width) in widths.indexed) ...[
        SizedBox(width: i == 0 ? 1 : 3),
        SizedBox(
          width: width.toDouble(),
          child: RichText(
            textAlign: aligns[i],
            text: TextSpan(style: style, children: i < row.length ? row[i] : const []),
          ),
        ),
      ],
    ],
  );

  static int _widthOf(List<InlineSpan> spans) =>
      spans.map(_textOf).join().split('\n').map(UnicodeWidth.stringWidth).reduce(max);

  static String _textOf(InlineSpan span) =>
      span is TextSpan ? '${span.text ?? ''}${(span.children ?? const []).map(_textOf).join()}' : '';
}

/// The [natural] widths, with the widest columns cut until all fit into [room]. No column gets below 3.
List<int> columnWidths(List<int> natural, int room) {
  final widths = [for (final width in natural) max(1, width)];
  var over = widths.fold(0, (sum, width) => sum + width) - room;
  while (over > 0) {
    final widest = widths.indexOf(widths.reduce(max));
    if (widths[widest] <= 3) break;
    widths[widest]--;
    over--;
  }
  return widths;
}
