import 'dart:async';

import 'package:nocterm/nocterm.dart';

import 'theme.dart';

/// What a [CopyButton] shows and copies.
typedef CopyAction = ({String label, String text});

/// No-break spaces around a text that is no part of the reply: no text of a reply looks the same, so
/// `CopyArea` leaves it out of what the mouse selects.
String unselectable(String text) => '\u00a0$text\u00a0';
bool isUnselectable(String text) => text.startsWith(RegExp('[\u00a0✓]')) && text.endsWith('\u00a0');

/// A quiet button that always shows at the same place, so nothing moves or covers text. A click copies, and
/// a `✓` in front of the label says so for a moment.
class CopyButton extends StatefulComponent {
  const CopyButton({super.key, required this.action, required this.onCopy, this.boxed = false});

  final CopyAction action;
  final void Function(String text) onCopy;

  /// Whether it has a background, to stand over other text.
  final bool boxed;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _hovered = false;

  /// Runs while the button says that it copied.
  Timer? _copied;

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  void _hover(bool hovered) {
    if (hovered != _hovered) setState(() => _hovered = hovered);
  }

  void _copy() {
    component.onCopy(component.action.text);
    _copied?.cancel();
    setState(() => _copied = Timer(const Duration(seconds: 2), () => setState(() => _copied = null)));
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final box = TextStyle(color: palette.onAccent, backgroundColor: palette.accent);
    final boxed = component.boxed;
    return MouseRegion(
      onEnter: (_) => _hover(true),
      onExit: (_) => _hover(false),
      child: GestureDetector(
        onTap: _copy,
        child: Text(
          '${_copied != null ? '✓' : '\u00a0'}\u00a0${component.action.label}\u00a0',
          style: _copied != null
              ? TextStyle(color: palette.good, backgroundColor: boxed ? palette.toolBackground : null)
              // The box appears or goes away under the mouse.
              : boxed != _hovered
              ? box
              : TextStyle(
                  color: boxed ? palette.accent : palette.dim,
                  backgroundColor: boxed ? palette.toolBackground : null,
                ),
        ),
      ),
    );
  }
}

/// The line above a code block: `── dart ───────  copy ──`. It has no sides, so a selection of the
/// terminal gets only the code below.
class CodeHeader extends StatelessComponent {
  const CodeHeader({super.key, required this.label, required this.code, this.onCopy});

  final String label;
  final String code;

  /// Null: no button.
  final void Function(String text)? onCopy;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final line = Divider(color: palette.line);
    return Row(
      children: [
        SizedBox(width: 2, child: line),
        Text(unselectable(label), style: TextStyle(color: palette.dim)),
        Expanded(child: line),
        if (onCopy case final onCopy?) ...[
          CopyButton(action: (label: 'copy', text: code), onCopy: onCopy),
          SizedBox(width: 2, child: line),
        ],
      ],
    );
  }
}
