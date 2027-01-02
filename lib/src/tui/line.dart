import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';
// Nocterm does not export how it wraps a text, and how wide one is on the screen.
// ignore: implementation_imports
import 'package:nocterm/src/text/text_layout_engine.dart' show TextLayoutConfig, TextLayoutEngine;
// ignore: implementation_imports
import 'package:nocterm/src/utils/unicode_width.dart';

/// A piece of a line.
typedef LinePart = (String text, TextStyle? style);

/// One line of [width] columns: [left], then [right] at its end. The last part of [left] is cut when both do
/// not fit, at its start with [keepEnd]; [right] is cut only when it is wider than the line.
Component partLine(int width, List<LinePart> left, List<LinePart> right, {bool keepEnd = false}) {
  final end = widthOf(right) > width ? [(cutText(right.map((p) => p.$1).join(), width), right.first.$2)] : right;
  final room = width - widthOf(end) - (end.isEmpty ? 0 : 1);
  final before = widthOf(left.sublist(0, left.length - 1));
  final (text, style) = left.last;
  // With no room for the last part, nothing at the left shows. An empty one, as in a full bar, needs none.
  final start = room > before || room == before && text.isEmpty
      ? [...left.take(left.length - 1), (cutText(text, room - before, keepEnd: keepEnd), style)]
      : <LinePart>[];
  final gap = max(0, width - widthOf(start) - widthOf(end));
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

int textWidth(String text) => UnicodeWidth.stringWidth(text);
int widthOf(List<LinePart> parts) => parts.fold(0, (sum, part) => sum + textWidth(part.$1));

/// The lines of [text] on a screen of [width] columns.
List<String> wrapText(String text, int width) => [
  for (final line in text.split('\n'))
    ...TextLayoutEngine.layout(line, TextLayoutConfig(maxWidth: max(1, width))).lines,
];

/// [text] in at most [width] columns, with `…` where it is cut.
String cutText(String text, int width, {bool keepEnd = false}) {
  if (textWidth(text) <= width) return text;
  if (width <= 0) return '';
  final signs = text.runes.map(String.fromCharCode).toList();
  var (kept, used) = ('', 1);
  for (final sign in keepEnd ? signs.reversed : signs) {
    used += textWidth(sign);
    if (used > width) break;
    kept = keepEnd ? '$sign$kept' : '$kept$sign';
  }
  return keepEnd ? '…$kept' : '$kept…';
}
