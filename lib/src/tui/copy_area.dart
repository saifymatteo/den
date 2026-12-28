import 'package:nocterm/nocterm.dart';

/// Gives [onCopy] the text in [child] that a mouse drag selects, when the
/// button is released.
///
/// Nocterm's [SelectionArea] marks the text, but the string it reports has a
/// line break at each soft wrap and no blank lines. So this reads the marked
/// text itself.
class CopyArea extends StatefulComponent {
  const CopyArea({super.key, required this.onCopy, required this.child});

  final void Function(String text) onCopy;

  final Component child;

  @override
  State<CopyArea> createState() => _CopyAreaState();
}

class _CopyAreaState extends State<CopyArea> {
  void _onReleased(String _) {
    final text = _selectedText();
    // A click selects nothing and keeps the clipboard.
    if (text.trim().isNotEmpty) component.onCopy(text);
  }

  /// The marked text from top to bottom, with the line breaks and blank rows of the screen
  /// between two texts, but none where a long line wraps.
  String _selectedText() {
    final marked = <Selectable>[];
    void visit(RenderObject node) {
      if (node is Selectable && node.hasSelection) marked.add(node);
      node.visitChildren(visit);
    }

    _renderObject(context as Element)?.visitChildren(visit);

    final text = StringBuffer();
    int? lastRow;
    var endsInSpace = false;
    for (final part in marked) {
      final row = part.globalPaintOffset.dy.floor();
      if (lastRow != null && row > lastRow) {
        text.write('\n' * (row - lastRow));
      } else if (lastRow != null && !endsInSpace) {
        text.write(' ');
      }
      final (a, b) = (part.selectionStart!, part.selectionEnd!);
      final (start, end) = a < b ? (a, b) : (b, a);
      final length = part.selectableText.length;
      final piece = part.selectableText.substring(start.clamp(0, length), end.clamp(0, length));
      text.write(piece);
      endsInSpace = piece.endsWith(' ');
      lastRow = row + part.size.height.floor() - 1;
    }
    return '$text';
  }

  static RenderObject? _renderObject(Element element) {
    if (element is RenderObjectElement) return element.renderObject;
    RenderObject? found;
    element.visitChildren((child) => found ??= _renderObject(child));
    return found;
  }

  @override
  Component build(BuildContext context) => SelectionArea(onSelectionCompleted: _onReleased, child: component.child);
}
