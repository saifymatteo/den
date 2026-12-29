import 'package:nocterm/nocterm.dart';

import 'copy_button.dart' show isUnselectable;

/// Gives [onCopy] the text in [child] that the mouse selects, when the button
/// is released. A drag selects by character. A double click selects a word,
/// and a drag from its second press selects by word.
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
  /// The longest time from the end of a click to the next press of a double click.
  static const _doubleClick = Duration(milliseconds: 400);

  /// The last click: the text it hit, the character in it, and the time.
  ({Selectable part, int at, DateTime time})? _click;
  bool _pressed = false;

  /// The area with the marked text: a press in another one clears it.
  static _CopyAreaState? _last;

  /// Whether this press came soon enough after [_click] to be a double click.
  bool _soon = false;

  /// Runs at each press and move, after Nocterm marked the text by character.
  void _onChanged(String _) {
    if (!_pressed) {
      _pressed = true;
      if (_last != this && (_last?.mounted ?? false)) {
        for (final part in _last!._marked()) {
          part.clearSelection();
        }
      }
      _last = this;
      final click = _click;
      _soon = click != null && DateTime.now().difference(click.time) < _doubleClick;
    }
    if (_soon) _growToWords();
  }

  void _onReleased(String _) {
    _pressed = false;
    // A click marks an empty range, which tells where it was.
    final hit = _marked().firstOrNull;
    _click = hit == null || hit.hasSelection ? null : (part: hit, at: hit.selectionStart!, time: DateTime.now());
    final text = _selectedText();
    // A click selects nothing and keeps the clipboard.
    if (text.trim().isNotEmpty) component.onCopy(text);
  }

  /// Moves both ends of the marked text out to the ends of their words, when
  /// the drag started where [_click] was.
  void _growToWords() {
    final (click, marked) = (_click!, _marked());
    if (marked.isEmpty) return;
    bool near(int? at) => (at! - click.at).abs() <= 1;
    final sameSpot = marked.any((m) => m == click.part && (near(m.selectionStart) || near(m.selectionEnd)));
    if (!sameSpot) return;
    for (final part in {marked.first, marked.last}) {
      final (start, end) = _range(part);
      part.setSelectionRange(
        part == marked.first ? _wordAt(part.selectableText, start).$1 : start,
        part == marked.last ? _wordAt(part.selectableText, end > start ? end - 1 : end).$2 : end,
      );
    }
  }

  /// The signs that end a word, as in Ghostty: a path or an option is one word.
  static final _boundary = RegExp(r'''[\s'"│`|:;,()\[\]{}<>$]''');

  /// The start and end of the word at [at]; on a boundary sign, of the run of such signs.
  static (int, int) _wordAt(String text, int at) {
    if (at >= text.length) return (text.length, text.length);
    final kind = _boundary.hasMatch(text[at]);
    var (start, end) = (at, at + 1);
    while (start > 0 && _boundary.hasMatch(text[start - 1]) == kind) {
      start--;
    }
    while (end < text.length && _boundary.hasMatch(text[end]) == kind) {
      end++;
    }
    return (start, end);
  }

  /// The texts with a marked range, which is empty after a click, from top to bottom.
  List<Selectable> _marked() {
    final marked = <Selectable>[];
    void visit(RenderObject node) {
      if (node is Selectable && node.selectionStart != null && !isUnselectable(node.selectableText)) {
        marked.add(node);
      }
      node.visitChildren(visit);
    }

    _renderObject(context as Element)?.visitChildren(visit);
    return marked;
  }

  /// The marked range of [part], in order and inside its text.
  static (int, int) _range(Selectable part) {
    final length = part.selectableText.length;
    final (a, b) = (part.selectionStart!.clamp(0, length), part.selectionEnd!.clamp(0, length));
    return a < b ? (a, b) : (b, a);
  }

  /// The marked text from top to bottom, with the line breaks and blank rows of the screen
  /// between two texts, but none where a long line wraps.
  String _selectedText() {
    final text = StringBuffer();
    int? lastRow;
    var endsInSpace = false;
    for (final part in _marked().where((m) => m.hasSelection)) {
      final row = part.globalPaintOffset.dy.floor();
      if (lastRow != null && row > lastRow) {
        text.write('\n' * (row - lastRow));
      } else if (lastRow != null && !endsInSpace) {
        text.write(' ');
      }
      final (start, end) = _range(part);
      final piece = part.selectableText.substring(start, end);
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
  Component build(BuildContext context) =>
      SelectionArea(onSelectionChanged: _onChanged, onSelectionCompleted: _onReleased, child: component.child);
}
