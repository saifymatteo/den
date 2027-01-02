import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';

import '../core/control_characters.dart';
import '../core/image_file.dart';
import 'image_view.dart';
import 'line.dart';
import 'scroll_thumb.dart';
import 'theme.dart';

/// The `preview` of an option, and how many rows it needs. It keeps what it found out, because a form asks on each frame.
class OptionPreview {
  OptionPreview(Map<Object?, Object?> preview) : _text = '${preview['text']}', image = preview['image'] as String?;

  final String _text;

  /// The path of the image, if it has one.
  final String? image;

  /// Why the image cannot show; null when it can.
  late final String? _problem = _problemOf(image!);

  static String? _problemOf(String path) {
    try {
      checkImage(path);
      return null;
    } on ImageProblem catch (e) {
      return e.reason;
    }
  }

  /// Whether the image shows, and not the text in its place. [terminalDraws]: whether the terminal can draw one.
  bool showsImage({required bool terminalDraws}) => terminalDraws && image != null && _problem == null;

  (int, List<String>)? _wrapped;

  /// The lines of the text on [width] columns.
  List<String> lines(int width) {
    if (_wrapped case (final known, final lines) when known == width) return lines;
    // With a path as its text, the link says it already.
    final all = image?.endsWith(_text) ?? false ? const <String>[] : gridLines(_text, width);
    _wrapped = (width, all);
    return all;
  }

  /// The rows of the link to the image on [width] columns.
  int linkRows(int width) => image == null ? 0 : wrapText([oneLine(image!), ?_problem].join(' · '), width).length;

  /// The rows that it needs on [width] columns. An image gets those of a square one: den knows its shape only later,
  /// and then the form must not jump.
  int rows(int width, {required bool terminalDraws}) =>
      linkRows(width) + (showsImage(terminalDraws: terminalDraws) ? width ~/ 2 : lines(width).length);

  /// Whether the text is longer than its [place]. An image always fits.
  bool scrolls(PreviewPlace place, {required bool terminalDraws}) =>
      !showsImage(terminalDraws: terminalDraws) && rows(place.textColumns, terminalDraws: terminalDraws) > place.rows;
}

/// The lines of [text] in a grid of [width] columns. Each sign keeps its column, so a drawing keeps its shape. Only a
/// line that is too long wraps.
List<String> gridLines(String text, int width) => [
  for (final line in text.split('\n').map(_withoutTabs))
    if (textWidth(line) <= width) line else ...wrapText(line, width),
];

/// [line] with spaces up to the next multiple of 8 columns for each tab, as in a terminal.
String _withoutTabs(String line) {
  if (!line.contains('\t')) return line;
  final [first, ...others] = line.split('\t');
  return others.fold(first, (start, part) => '$start${' ' * (8 - textWidth(start) % 8)}$part');
}

/// Where the preview of a question stands, the same for each of its options, so the form does not jump when the mark
/// moves.
class PreviewPlace {
  PreviewPlace._({
    required this.beside,
    required this.width,
    required this.rows,
    required this.pageWidth,
    required this.pageRows,
  });

  /// From this width on, the preview stands beside the options, and else below them. A screen of 120 columns leaves 79
  /// next to the sidebar.
  static const _wide = 70;

  /// Divides [width] columns and [room] rows between the options and the preview. [pageRowsAt] gives the rows that the
  /// options need on a width, and [rowsAt] those of the highest preview. Null when there is no room for one.
  static PreviewPlace? of({
    required int width,
    required int room,
    required int Function(int width) pageRowsAt,
    required int Function(int width) rowsAt,
  }) {
    if (width >= _wide) {
      final pageWidth = width * 2 ~/ 5;
      // Between them a line, with a blank column after it.
      final previewWidth = width - pageWidth - 2;
      final rows = min(room, max(pageRowsAt(pageWidth), rowsAt(_textColumns(previewWidth))));
      if (rows < 1) return null;
      return PreviewPlace._(beside: true, width: previewWidth, rows: rows, pageWidth: pageWidth, pageRows: rows);
    }
    // Between them a line. The options get what the preview leaves, and at least half of the room.
    final pageNeeds = pageRowsAt(width);
    final rows = min(rowsAt(_textColumns(width)), max(room ~/ 2 - 1, room - pageNeeds - 1));
    if (rows < 1) return null;
    final pageRows = min(pageNeeds, room - rows - 1);
    return PreviewPlace._(beside: false, width: width, rows: rows, pageWidth: width, pageRows: pageRows);
  }

  final bool beside;

  /// The size of the preview.
  final int width;
  final int rows;

  /// The columns for its text: the last one is for the thumb that shows how far the user scrolled.
  int get textColumns => _textColumns(width);
  static int _textColumns(int width) => max(1, width - 1);

  /// The size of the options.
  final int pageWidth;
  final int pageRows;
}

/// The options of a question, [page], and the preview of the marked one in its [place].
class PageWithPreview extends StatelessComponent {
  const PageWithPreview({
    super.key,
    required this.place,
    required this.page,
    required this.preview,
    required this.hasOption,
    required this.terminalDraws,
    required this.controller,
  });

  final PreviewPlace place;
  final Component page;

  /// Null when no option has the mark, or one without a preview.
  final OptionPreview? preview;
  final bool hasOption;
  final bool terminalDraws;

  /// Scrolls a text that is longer than its place, as the mouse wheel does.
  final ScrollController controller;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final options = _box(place.pageWidth, place.pageRows, page);
    final shown = _box(place.width, place.rows, switch (preview) {
      final preview? => _preview(preview),
      null => Text(hasOption ? 'No preview' : '', style: TextStyle(color: palette.dim)),
    });
    if (place.beside) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          options,
          _box(1, place.rows, VerticalDivider(color: palette.line)),
          const SizedBox(width: 1),
          shown,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        options,
        Text('┄' * place.width, style: TextStyle(color: palette.line), maxLines: 1),
        shown,
      ],
    );
  }

  static Component _box(int width, int rows, Component child) =>
      SizedBox(width: width.toDouble(), height: rows.toDouble(), child: child);

  /// The link to the image, if there is one, and under it the image or the text.
  Component _preview(OptionPreview preview) {
    final columns = place.textColumns;
    final image = preview.image;
    final linkRows = min(place.rows, preview.linkRows(columns));
    final rows = place.rows - linkRows;
    final showsImage = preview.showsImage(terminalDraws: terminalDraws) && rows > 0;
    final lines = showsImage ? const <String>[] : preview.lines(columns);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (image != null)
          _box(
            columns,
            showsImage ? place.rows : linkRows,
            ClipRect(
              child: ImageView(image, key: ValueKey(image), maxRows: max(1, rows), place: 'form'),
            ),
          ),
        if (!showsImage && rows > 0)
          _box(
            place.width,
            rows,
            ScrollThumb(
              controller: controller,
              child: ListView.builder(
                controller: controller,
                itemExtent: 1,
                lazy: true,
                itemCount: lines.length,
                itemBuilder: (_, i) => Text(lines[i], softWrap: false, maxLines: 1),
              ),
            ),
          ),
      ],
    );
  }
}
