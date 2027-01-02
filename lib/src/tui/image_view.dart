import 'dart:io';
import 'dart:math';

import 'package:nocterm/nocterm.dart';
// Nocterm does not export what draws text in a cell.
// ignore: implementation_imports
import 'package:nocterm/src/framework/terminal_canvas.dart';

import '../core/control_characters.dart';
import '../core/image_file.dart';
import 'link.dart';
import 'picture.dart';
import 'placeholder_marks.dart';
import 'terminal_images.dart';
import 'theme.dart';

/// Gives the images of the terminal to each [ImageView] below.
class ImageScope extends InheritedComponent {
  const ImageScope({super.key, required this.images, required super.child});

  final TerminalImages images;

  static TerminalImages? of(BuildContext context) =>
      context.dependOnInheritedComponentOfExactType<ImageScope>()?.images;

  @override
  bool updateShouldNotify(ImageScope oldComponent) => images != oldComponent.images;
}

/// The image file at [path]: its path as a link that opens it, and under it the image, where the terminal can draw it.
/// When the file cannot show, the reason stands after the path.
class ImageView extends StatefulComponent {
  const ImageView(this.path, {super.key, this.text, this.size, this.maxRows, this.place = 'transcript'});

  /// The absolute path.
  final String path;

  /// What the image shows, in one line. It stands before the path.
  final String? text;

  /// The pixels of the image, if they are known. The view then has its height before den read the file.
  final (int width, int height)? size;

  /// The most rows that the image takes, without the line of the path.
  final int? maxRows;

  /// The part of the screen. Two parts can show the same file in two sizes, so each needs a name of its own.
  final String place;

  @override
  State<ImageView> createState() => _ImageViewState();
}

class _ImageViewState extends State<ImageView> {
  TerminalImages? _images;
  Picture? _picture;
  String? _problem;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final images = ImageScope.of(context);
    if (images != _images) {
      _images?.removeListener(_onImages);
      _images = images?..addListener(_onImages);
    }
    _open();
  }

  @override
  void didUpdateComponent(ImageView oldComponent) {
    super.didUpdateComponent(oldComponent);
    if (component.path != oldComponent.path) _open();
  }

  @override
  void dispose() {
    _images?.removeListener(_onImages);
    super.dispose();
  }

  /// The terminal answered what it can do, or the size of a cell.
  void _onImages() => setState(() {
    if (_picture == null) _open();
  });

  /// Checks the file, and reads it when the terminal can draw it.
  void _open() {
    final (images, path) = (_images, component.path);
    _picture = null;
    _problem = null;
    try {
      checkImage(path);
    } on ImageProblem catch (e) {
      _problem = e.reason;
      return;
    }
    if (images == null || !images.draws) return;
    _picture = images.files.kept(path);
    if (_picture == null) _read(images, path);
  }

  Future<void> _read(TerminalImages images, String path) async {
    Picture? picture;
    String? problem;
    try {
      picture = await images.files.read(path);
    } on ImageProblem catch (e) {
      problem = e.reason;
    }
    if (!mounted || path != component.path) return;
    setState(() {
      _picture = picture;
      _problem = problem;
    });
  }

  @override
  Component build(BuildContext context) {
    final (images, picture) = (_images, _picture);
    final size = picture != null ? (picture.width, picture.height) : component.size;
    final caption = _caption(Palette.of(context));
    if (images == null || !images.draws || _problem != null || size == null) return caption;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        caption,
        _Placeholders(
          images: images,
          picture: picture,
          size: size,
          cell: images.cell,
          maxRows: min(component.maxRows ?? placeholderMarks.length, placeholderMarks.length),
          place: component.place,
        ),
      ],
    );
  }

  Component _caption(Palette palette) {
    final shown = oneLine(component.path);
    final target = _fileLink(component.path);
    final text = component.text;
    return RichText(
      text: TextSpan(
        children: [
          if (text != null && text != shown)
            TextSpan(
              text: '${oneLine(text)} · ',
              style: TextStyle(color: palette.dim),
            ),
          TextSpan(
            text: shown,
            style: TextStyle(
              color: target == null ? palette.link : LinkColor(palette.link, target),
              decoration: TextDecoration.underline,
            ),
          ),
          if (_problem case final problem?)
            TextSpan(
              text: ' · $problem',
              style: TextStyle(color: palette.warning),
            ),
        ],
      ),
    );
  }

  /// The address of the file at [path], with each special sign encoded. Null for a path that this system cannot have,
  /// in a session from another one.
  static String? _fileLink(String path) {
    try {
      return linkTarget('${Uri.file(path, windows: Platform.isWindows)}');
    } on ArgumentError {
      return null;
    }
  }
}

/// The room of an image, and its placeholders once den read it.
class _Placeholders extends SingleChildRenderObjectComponent {
  const _Placeholders({
    required this.images,
    required this.picture,
    required this.size,
    required this.cell,
    required this.maxRows,
    required this.place,
  });

  final TerminalImages images;
  final Picture? picture;
  final (int width, int height) size;
  final ({int width, int height}) cell;
  final int maxRows;
  final String place;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPlaceholders(this);

  @override
  void updateRenderObject(BuildContext context, _RenderPlaceholders renderObject) => renderObject.update(this);
}

class _RenderPlaceholders extends RenderObject {
  _RenderPlaceholders(this._view);
  _Placeholders _view;
  var _columns = 0;
  var _rows = 0;

  void update(_Placeholders view) {
    _view = view;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final widest = constraints.maxWidth.isFinite ? constraints.maxWidth.toInt() : placeholderMarks.length;
    final (columns, rows) = _fit(_view.size, _view.cell, min(widest, placeholderMarks.length), _view.maxRows);
    _columns = columns;
    _rows = rows;
    size = constraints.constrain(Size(_columns.toDouble(), _rows.toDouble()));
  }

  /// The cells for an image of [size]: no more than its own pixels need, and in its own shape.
  static (int columns, int rows) _fit(
    (int width, int height) size,
    ({int width, int height}) cell,
    int maxColumns,
    int maxRows,
  ) {
    final (width, height) = size;
    // How many rows one column of the image is high.
    final shape = height / width * cell.width / cell.height;
    final columns = min((width / cell.width).ceil(), maxColumns);
    final rows = (columns * shape).round();
    if (rows <= maxRows) return (max(1, columns), max(1, rows));
    return (max(1, (maxRows / shape).round()), max(1, maxRows));
  }

  @override
  void paint(TerminalCanvas canvas, Offset offset) {
    super.paint(canvas, offset);
    final picture = _view.picture;
    if (picture == null) return;
    final id = _view.images.show(picture, _view.place, _columns, _rows);
    final style = TextStyle(color: _PlainColor(TerminalImages.colorOf(id)));
    final top = offset.dy.round();
    final end = min(_rows, canvas.area.height.round() - top);
    for (var row = max(0, -top); row < end; row++) {
      for (var column = 0; column < _columns; column++) {
        final at = offset + Offset(column.toDouble(), row.toDouble());
        canvas.drawText(at, TerminalImages.cellText(id, row, column), style: style);
      }
    }
  }
}

/// One of the 256 colors by its number, which Nocterm must not change into another form: for the terminal, it is a
/// part of the id of the image.
class _PlainColor extends Color {
  const _PlainColor(this._index) : super.fromRGB(0, 0, _index);
  final int _index;

  @override
  String toAnsi({bool background = false}) => '\x1b[38;5;${_index}m';
}
