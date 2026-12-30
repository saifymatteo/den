import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';
// Nocterm does not export how wide a text is on the screen.
// ignore: implementation_imports
import 'package:nocterm/src/utils/unicode_width.dart';

import 'copy_button.dart';
import 'theme.dart';

/// The cells of a row.
typedef TableCells = List<List<InlineSpan>>;

/// A table in a grid. On a narrow screen the widest columns shrink and their cells wrap; then a line stands
/// between the rows too. When even that does not fit, each cell gets a line of its own, `Header: cell`. The lines
/// are no text, so a drag copies only the cells. The copy buttons stand in the border at the top.
class TableView extends StatelessComponent {
  const TableView({
    super.key,
    required this.header,
    required this.rows,
    required this.aligns,
    this.actions = const [],
    this.onCopy,
    this.color,
  });

  final TableCells header;
  final List<TableCells> rows;
  final List<TextAlign> aligns;
  final List<CopyAction> actions;

  /// Null: no buttons.
  final void Function(String text)? onCopy;

  /// The color of the text; null: that of the terminal.
  final Color? color;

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
      // On a narrow screen the first buttons stay. Each has a corner of the grid at both sides.
      int widthFor(Iterable<CopyAction> actions) => CopyLine.widthOf([for (final action in actions) action.label]) + 2;
      var shown = onCopy == null ? const <CopyAction>[] : actions;
      while (shown.isNotEmpty && widthFor(shown) > constraints.maxWidth) {
        shown = shown.sublist(0, shown.length - 1);
      }
      final copyLine = shown.isEmpty ? null : CopyLine(actions: shown, onCopy: onCopy!);
      final widths = columnWidths(natural, room);
      if (widths.fold(0, (sum, width) => sum + width) > room) return _list(line: Divider(color: color), copyLine);
      final wraps = [for (final (i, width) in widths.indexed) width < natural[i]].contains(true);
      int sum() => widths.fold(0, (sum, width) => sum + width);
      // A table that is smaller than its buttons gets a wider last column.
      final missing = widthFor(shown) - lines - sum();
      if (copyLine != null && missing > 0) widths.last += missing;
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
                    _row(header, widths, TextStyle(color: this.color, fontWeight: FontWeight.bold)),
                    line,
                    for (final (i, row) in rows.indexed) ...[
                      if (wraps && i > 0) line,
                      _row(row, widths, TextStyle(color: this.color)),
                    ],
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
              if (copyLine != null) Positioned(top: 0, right: 1, child: copyLine),
            ],
          ),
        ),
      );
    },
  );

  /// The table without a grid: a line above each row, and the cells of the row under each other.
  Component _list(CopyLine? copyLine, {required Component line}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(child: line),
          ?copyLine,
        ],
      ),
      for (final (i, row) in rows.indexed) ...[
        if (i > 0) line,
        for (final (column, cell) in row.indexed)
          RichText(
            text: TextSpan(
              style: TextStyle(color: color),
              children: [
                TextSpan(
                  style: const TextStyle(fontWeight: FontWeight.bold),
                  children: header[column],
                ),
                const TextSpan(text: ': '),
                ...cell,
              ],
            ),
          ),
      ],
      line,
    ],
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
