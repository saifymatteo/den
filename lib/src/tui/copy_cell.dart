import 'package:nocterm/nocterm.dart';

/// A button of a [CopyCell]: its label and what it copies.
typedef CopyAction = ({String label, String text});

/// Shows [actions] as buttons at the top right of [child] while the mouse is on it.
class CopyCell extends StatefulComponent {
  const CopyCell({super.key, required this.actions, required this.onCopy, required this.child});

  final List<CopyAction> actions;
  final void Function(String text) onCopy;
  final Component child;

  /// No-break spaces around the label: no text of a reply looks the same, so
  /// `CopyArea` can tell the buttons from the text that the mouse selects.
  static String _button(String label) => '\u00a0$label\u00a0';
  static bool isButton(String text) => text.startsWith('\u00a0') && text.endsWith('\u00a0');

  @override
  State<CopyCell> createState() => _CopyCellState();
}

class _CopyCellState extends State<CopyCell> {
  bool _hovered = false;

  void _set(bool hovered) {
    if (hovered != _hovered) setState(() => _hovered = hovered);
  }

  // A drag selects text: the buttons stay away until the button is up.
  void _enter(MouseEvent event) => event.isPrimaryButtonDown ? null : _set(true);
  void _exit(MouseEvent _) => _set(false);

  @override
  Component build(BuildContext context) => MouseRegion(
    opaque: false,
    onEnter: _enter,
    onHover: _enter,
    onExit: _exit,
    child: Stack(
      children: [
        component.child,
        if (_hovered)
          Positioned(
            top: 0,
            right: 0,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (i, action) in component.actions.indexed) ...[
                  if (i > 0) const SizedBox(width: 1),
                  GestureDetector(
                    onTap: () => component.onCopy(action.text),
                    child: Text(
                      CopyCell._button(action.label),
                      style: const TextStyle(color: Color(0x1d1f21), backgroundColor: Color(0xe5c07b)),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    ),
  );
}
