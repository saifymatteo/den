import 'dart:async';

import 'package:nocterm/nocterm.dart';

import 'theme.dart';

/// What a [CopyButton] shows and copies.
typedef CopyAction = ({String label, String text});

/// No-break spaces around a text that is no part of the reply: no text of a reply looks the same, so
/// `CopyArea` leaves it out of what the mouse selects.
String unselectable(String text) => '\u00a0$text\u00a0';
bool isUnselectable(String text) => text.startsWith('\u00a0') && text.endsWith('\u00a0');

/// A quiet button of a [CopyLine]. A click copies, and a `✓` takes the place of the label for a moment.
class CopyButton extends StatefulComponent {
  const CopyButton({super.key, required this.action, required this.onCopy});

  final CopyAction action;
  final void Function(String text) onCopy;

  /// The columns of a button with [label].
  static int widthOf(String label) => label.length + 2;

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

  /// `✓` in the middle of the room of [label], so the buttons beside it stay where they are.
  static String _done(String label) {
    final text = label.length >= '✓ copied'.length ? '✓ copied' : '✓';
    return text.padLeft((label.length + text.length) ~/ 2, '\u00a0').padRight(label.length, '\u00a0');
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final label = component.action.label;
    return MouseRegion(
      onEnter: (_) => _hover(true),
      onExit: (_) => _hover(false),
      child: GestureDetector(
        onTap: _copy,
        child: Text(
          unselectable(_copied != null ? _done(label) : label),
          style: _copied != null
              ? TextStyle(color: palette.good)
              : _hovered
              ? TextStyle(color: palette.onAccent, backgroundColor: palette.accent)
              : TextStyle(color: palette.dim),
        ),
      ),
    );
  }
}

/// The one look of all copy buttons: `── copy text ──`, at the top right of what they copy.
class CopyLine extends StatelessComponent {
  const CopyLine({super.key, required this.actions, required this.onCopy});

  final List<CopyAction> actions;
  final void Function(String text) onCopy;

  /// The columns of a line with buttons for [labels].
  static int widthOf(Iterable<String> labels) => labels.fold(4, (sum, label) => sum + CopyButton.widthOf(label));

  @override
  Component build(BuildContext context) {
    final end = SizedBox(width: 2, child: Divider(color: Palette.of(context).line));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        end,
        for (final action in actions) CopyButton(action: action, onCopy: onCopy),
        end,
      ],
    );
  }
}

/// The line above a code block: `── dart ─────── copy code ──`. It has no sides, so a selection of the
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
        if (onCopy case final onCopy?) CopyLine(actions: [(label: 'copy code', text: code)], onCopy: onCopy),
      ],
    );
  }
}
