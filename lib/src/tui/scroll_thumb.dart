import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';
// Nocterm does not export what a render object paints on.
// ignore: implementation_imports
import 'package:nocterm/src/framework/terminal_canvas.dart';

import 'theme.dart';

/// Keeps the last column of [child] free and shows there which part of all the content is on the screen. It is
/// Nocterm's scrollbar without the arrows and the track, which would stand next to the line of the sidebar.
class ScrollThumb extends SingleChildRenderObjectComponent {
  const ScrollThumb({super.key, required this.controller, required super.child});

  final ScrollController controller;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderScrollThumb(controller, Palette.of(context).dim);

  @override
  void updateRenderObject(BuildContext context, RenderScrollbar renderObject) => renderObject
    ..controller = controller
    ..thumbColor = Palette.of(context).dim;
}

class _RenderScrollThumb extends RenderScrollbar {
  // Without `thumbVisibility` the base class paints only the child.
  _RenderScrollThumb(ScrollController controller, Color color)
    : super(controller: controller, thumbVisibility: false, thickness: 1, trackColor: color, thumbColor: color);

  @override
  void paint(TerminalCanvas canvas, Offset offset) {
    super.paint(canvas, offset);
    final scroll = controller!;
    final hidden = scroll.maxScrollExtent;
    if (hidden <= 0) return;
    final rows = size.height.toInt();
    final height = max(1, (rows * scroll.viewportDimension / (hidden + scroll.viewportDimension)).round());
    final top = ((rows - height) * (scroll.offset / hidden).clamp(0, 1)).round();
    for (var y = top; y < top + height; y++) {
      canvas.drawText(offset + Offset(size.width - 1, y.toDouble()), '▐', style: TextStyle(color: thumbColor));
    }
  }
}
