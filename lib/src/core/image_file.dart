/// Reads an image file, for the core and for the TUI. Each function blocks, so a large file needs an isolate.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A file above this size is not decoded.
const _maxSource = 50 * 1024 * 1024;

/// An image with more pixels is not decoded: a pixel takes up to 4 bytes of memory, and a small file can have very many.
const _maxPixels = 50 * 1000 * 1000;

/// Why a file is no image that den can show, as the end of a sentence: `the file does not exist`.
class ImageProblem implements Exception {
  ImageProblem(this.reason);
  final String reason;

  @override
  String toString() => reason;
}

/// The file is an image, but one that is too large for den.
class ImageTooLarge extends ImageProblem {
  ImageTooLarge(super.reason);
}

/// The bytes of the PNG, JPEG, GIF or WebP file at [path]. Throws [ImageProblem].
Uint8List readImage(String path) {
  checkImage(path);
  return _reading(() => File(path).readAsBytesSync());
}

/// Reads only the start of the file at [path]. Throws [ImageProblem] when it is no PNG, JPEG, GIF or WebP file.
void checkImage(String path) {
  final type = FileSystemEntity.typeSync(path);
  if (type == FileSystemEntityType.notFound) throw ImageProblem('the file does not exist');
  // A read of a pipe can wait without an end.
  if (type != FileSystemEntityType.file) throw ImageProblem('it is no file');
  final (head, length) = _reading(() {
    final file = File(path).openSync();
    try {
      return (file.readSync(12), file.lengthSync());
    } finally {
      file.closeSync();
    }
  });
  if (imageKind(head) == null) throw ImageProblem('it is no PNG, JPEG, GIF or WebP image');
  if (length > _maxSource) throw ImageTooLarge('it is larger than 50 MB');
}

/// Throws [ImageProblem] when the header of [bytes] gives too many pixels. A header that it cannot read passes: the
/// decoder then reports the file.
void checkPixels(Uint8List bytes) {
  final img.DecodeInfo? size;
  try {
    size = img.findDecoderForData(bytes)?.startDecode(bytes);
  } catch (_) {
    return;
  }
  if (size != null && size.width * size.height > _maxPixels) {
    throw ImageTooLarge('it has ${size.width}x${size.height} pixels; den takes up to 50 million');
  }
}

/// The first frame of the image in [bytes], upright. Throws [ImageProblem].
img.Image decodeImage(Uint8List bytes) {
  checkPixels(bytes);
  try {
    if (img.findDecoderForData(bytes)?.decode(bytes, frame: 0) case final image?) return img.bakeOrientation(image);
  } catch (_) {
    // The decoders throw many types on a broken file.
  }
  throw ImageProblem('den cannot decode it');
}

/// The image format that the first 12 bytes of a file name, or null.
String? imageKind(Uint8List head) {
  final text = latin1.decode(head.take(12).toList());
  if (text.startsWith('\x89PNG\r\n\x1a\n')) return 'png';
  if (text.startsWith('\xff\xd8\xff')) return 'jpg';
  if (text.startsWith('GIF87a') || text.startsWith('GIF89a')) return 'gif';
  if (text.length == 12 && text.startsWith('RIFF') && text.endsWith('WEBP')) return 'webp';
  return null;
}

T _reading<T>(T Function() read) {
  try {
    return read();
  } on FileSystemException catch (e) {
    throw ImageProblem('den cannot read it (${e.osError?.message ?? e.message})');
  }
}
