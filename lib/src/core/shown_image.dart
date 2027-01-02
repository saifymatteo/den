import 'dart:isolate';

import '../lua/host.dart' show HostError;
import 'confine.dart';
import 'control_characters.dart';
import 'image_file.dart';

/// The [message] `shown_image` in one line, for a client that cannot draw: its text and its path, or only the path when
/// the text says the same.
String shownImageLine(Map<String, Object?> message) {
  final (text, path) = ('${message['text']}', oneLine('${message['path']}'));
  return text == path ? path : '$text: $path';
}

/// An image file that an extension shows to the user with `den.ui.image` (ADR 0043). The clients and the session file
/// get the path and never the image.
class ShownImage {
  ShownImage._(this.path, this._text, this._width, this._height);

  /// The absolute path, with each sign of it: a client must take the control characters out before it shows the path.
  final String path;

  /// What the image shows, in one line.
  final String _text;

  /// The size in pixels of the upright image, so that a client can keep the room for it before it read the file.
  final int _width;
  final int _height;

  /// Checks what the extension gave, `{path, text}`, and decodes the file once, so that the model learns of a broken one.
  /// Throws [HostError].
  static Future<ShownImage> of(Map<String, Object?> given, String cwd) async {
    final {'path': path, 'text': text} = {'path': null, 'text': null, ...given};
    if (path is! String || path.isEmpty) throw HostError('den.ui.image: path must be a string');
    if (text is! String?) throw HostError('den.ui.image: text must be a string or nil');
    final full = absolutePath(resolvePath(path, cwd));
    try {
      final (width, height) = await Isolate.run(() => _sizeOf(full));
      final line = oneLine(text ?? '').trim();
      return ShownImage._(full, line.isEmpty ? oneLine(full) : line, width, height);
    } on ImageProblem catch (e) {
      throw HostError('den.ui.image: cannot show $path: $e');
    }
  }

  static (int, int) _sizeOf(String path) {
    final image = decodeImage(readImage(path));
    return (image.width, image.height);
  }

  /// The fields of the message and of the log entry.
  Map<String, Object?> data({required String from}) => {
    'from': from,
    'path': path,
    'text': _text,
    'width': _width,
    'height': _height,
  };
}
