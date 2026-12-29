import 'package:nocterm/nocterm.dart';

import 'copy_button.dart';
import 'theme.dart';

/// A part of the transcript that the user can copy alone. While the mouse is on it, a small `⋯` shows at its top
/// right; the mouse on that opens the buttons of [actions], until it leaves the cell.
class CopyCell extends StatefulComponent {
  const CopyCell({super.key, required this.actions, required this.onCopy, required this.child});

  /// Read when the buttons open: the text can still grow until then.
  final List<CopyAction> Function() actions;
  final void Function(String text) onCopy;
  final Component child;

  /// The columns of the `⋯`, for a child that keeps its text off it.
  static const badgeWidth = 3;

  @override
  State<CopyCell> createState() => _CopyCellState();
}

class _CopyCellState extends State<CopyCell> {
  bool _hovered = false;
  bool _open = false;

  void _enter(MouseEvent event) {
    // A drag selects text: the badge stays away until the button is up.
    if (_hovered || event.isPrimaryButtonDown) return;
    setState(() => _hovered = true);
  }

  void _leave(MouseEvent _) {
    if (_hovered) setState(() => _hovered = _open = false);
  }

  void _openMenu() {
    if (!_open) setState(() => _open = true);
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    return MouseRegion(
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
              child: _open
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, action) in component.actions().indexed) ...[
                          if (i > 0) const SizedBox(width: 1),
                          CopyButton(action: action, onCopy: component.onCopy, boxed: true),
                        ],
                      ],
                    )
                  : MouseRegion(
                      onEnter: (_) => _openMenu(),
                      // Without mouse moves, as in tmux, a click opens it.
                      child: GestureDetector(
                        onTap: _openMenu,
                        child: Text(
                          unselectable('⋯'),
                          style: TextStyle(
                            color: palette.onAccent,
                            backgroundColor: palette.accent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}
