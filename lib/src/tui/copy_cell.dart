import 'package:nocterm/nocterm.dart';

import 'copy_button.dart';

/// A part of the transcript that the user can copy alone. While the mouse is on it, a [CopyLine] shows at the
/// right of its first row, which is blank in most cells, so the line covers no text.
class CopyCell extends StatefulComponent {
  const CopyCell({super.key, required this.actions, required this.onCopy, required this.child});

  /// Read when the buttons show: the text can still grow until then.
  final List<CopyAction> Function() actions;
  final void Function(String text) onCopy;
  final Component child;

  @override
  State<CopyCell> createState() => _CopyCellState();
}

class _CopyCellState extends State<CopyCell> {
  bool _hovered = false;

  void _enter(MouseEvent event) {
    // A drag selects text: the buttons stay away until the button of the mouse is up.
    if (_hovered || event.isPrimaryButtonDown) return;
    setState(() => _hovered = true);
  }

  void _leave(MouseEvent _) {
    if (_hovered) setState(() => _hovered = false);
  }

  @override
  Component build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: _enter,
    onHover: _enter,
    onExit: _leave,
    child: Stack(
      children: [
        component.child,
        if (_hovered)
          Positioned(
            top: 0,
            right: 0,
            child: CopyLine(actions: component.actions(), onCopy: component.onCopy),
          ),
      ],
    ),
  );
}
