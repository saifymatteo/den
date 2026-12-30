import 'package:nocterm/nocterm.dart';
// Nocterm does not export what draws a column.
// ignore: implementation_imports
import 'package:nocterm/src/components/render_flex.dart';
// ignore: implementation_imports
import 'package:nocterm/src/framework/terminal_canvas.dart';

/// A column over the whole width that draws only the children on the screen. Nocterm draws a block that is partly on
/// the screen as a whole, on each frame, so the open output of a tool with thousands of lines would be slow.
class LongColumn extends Column {
  const LongColumn({super.key, super.children}) : super(crossAxisAlignment: CrossAxisAlignment.stretch);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderLongColumn();
}

class _RenderLongColumn extends RenderFlex {
  _RenderLongColumn()
    : super(
        direction: Axis.vertical,
        mainAxisAlignment: MainAxisAlignment.start,
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        textDirection: TextDirection.ltr,
        verticalDirection: VerticalDirection.down,
      );

  // The overridden method draws all children. What it does besides only clears a flag, and a change asks for a frame
  // with or without that flag.
  @override
  // ignore: must_call_super
  void paint(TerminalCanvas canvas, Offset offset) {
    for (final child in children) {
      final at = offset + (child.parentData as FlexParentData).offset;
      if (at.dy + child.size.height <= 0) continue;
      if (at.dy >= canvas.area.height) break;
      child.paintWithContext(canvas, at);
    }
  }
}
