import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../core/image_file.dart';

/// An image file in the form that a terminal gets.
class Picture {
  Picture._({required this.data, required this.pixels, required this.width, required this.height});

  /// A PNG as base64: of a GIF the first frame, and of a large image a smaller copy.
  final String data;

  /// How many pixels the PNG has. The terminal keeps 4 bytes for each.
  final int pixels;

  /// The size in pixels of the upright image in the file.
  final int width;
  final int height;
}

/// More pixels than a transcript has cost time and megabytes, and nobody sees them.
const _maxWidth = 1600;
const _maxHeight = 6000;

/// Reads the image at [path] in an isolate: a photo takes more than half a second. Throws [ImageProblem].
Future<Picture> readPicture(String path) => Isolate.run(() => _read(path));

Picture _read(String path) {
  final bytes = readImage(path);
  if (imageKind(bytes) == 'png') {
    final info = _pngInfo(bytes);
    if (info.width <= _maxWidth && info.height <= _maxHeight) {
      return Picture._(
        data: base64.encode(bytes),
        pixels: info.width * info.height,
        width: info.width,
        height: info.height,
      );
    }
  }
  final image = decodeImage(bytes);
  final scale = min(1, min(_maxWidth / image.width, _maxHeight / image.height));
  final small = scale == 1
      ? image
      : img.copyResize(
          image,
          width: (image.width * scale).ceil(),
          height: (image.height * scale).ceil(),
          interpolation: img.Interpolation.average,
        );
  return Picture._(
    // A higher level takes much longer for a file that is little smaller.
    data: base64.encode(img.encodePng(small, level: 1)),
    pixels: small.width * small.height,
    width: image.width,
    height: image.height,
  );
}

img.DecodeInfo _pngInfo(Uint8List bytes) {
  try {
    if (img.PngDecoder().startDecode(bytes) case final info?) return info;
  } catch (_) {
    // As in [decodeImage].
  }
  throw ImageProblem('den cannot decode it');
}

/// The pictures read last, because the transcript drops and makes again what scrolls out and in.
class PictureFiles {
  static const _most = 20;
  final _kept = <String, _KeptFile>{};

  /// The picture at [path], if den read it and the file did not change since then.
  Picture? kept(String path) => _current(path)?.picture;

  /// Reads the picture at [path], once for views that ask at the same time. Throws [ImageProblem].
  Future<Picture> read(String path) {
    if (_current(path) case final file?) return file.reading;
    final file = _KeptFile(_stampOf(path), readPicture(path));
    _kept.remove(path);
    _kept[path] = file;
    if (_kept.length > _most) _kept.remove(_kept.keys.first);
    return file.reading;
  }

  void clear() => _kept.clear();

  _KeptFile? _current(String path) {
    final file = _kept[path];
    return file?.stamp == _stampOf(path) ? file : null;
  }

  static (DateTime, int) _stampOf(String path) {
    final stat = FileStat.statSync(path);
    return (stat.modified, stat.size);
  }
}

class _KeptFile {
  _KeptFile(this.stamp, this.reading) {
    reading.then<void>((read) => picture = read, onError: (_) {});
  }

  /// When the file changed last, and its size.
  final (DateTime, int) stamp;
  final Future<Picture> reading;
  Picture? picture;
}
