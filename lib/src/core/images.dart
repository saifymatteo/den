import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;

import '../lua/host.dart';

/// The model APIs refuse a larger image, and a refused image in the history
/// would fail every later turn. So den scales it down, as pi does.
const _maxSide = 2000;
const _maxBytes = 5 * 1024 * 1024 * 3 ~/ 4; // 5 MB as base64

/// A file above this size is not decoded.
const _maxSource = 50 * 1024 * 1024;

/// An image with more pixels is not decoded: a pixel takes up to 4 bytes of memory, and a small file can have very many.
const _maxPixels = 50 * 1000 * 1000;

final _id = RegExp(r'^[0-9a-f]{64}\.(png|jpg|gif|webp)$');

/// The marker of an image in a request body: a whole JSON string, or the end of a data URL.
final _marker = RegExp(r'(?<="|;base64,)den-image:([0-9a-f]{64}\.(?:png|jpg|gif|webp))(?=")');

/// The file of the image [id], for a client that shows the images of a tool result.
File imageFile(String dataDir, String id) => File([dataDir, 'images', id].join(Platform.pathSeparator));

/// Images of sessions: copies in `<dataDir>/images/`, named by their content.
/// The event log and Lua hold references `{id, media_type, bytes}` only.
class ImageStore {
  final String _dataDir;
  ImageStore(this._dataDir);

  File _file(String id) => imageFile(_dataDir, id);

  /// Serves `den.fs.image`: stores a copy of the image at [path]. Null when the
  /// file is missing or no PNG, JPEG, GIF or WebP image.
  Future<Map<String, Object?>?> add(String path) async {
    final file = File(path);
    if (await _kindOf(file) == null) return null;
    if (await file.length() > _maxSource) throw HostError('den.fs.image: $path is larger than 50 MB');
    final source = await file.readAsBytes();
    final size = _sizeOf(source);
    if (size != null && size.width * size.height > _maxPixels) {
      throw HostError('den.fs.image: $path has ${size.width}x${size.height} pixels; den takes up to 50 million');
    }
    final fitted = await Isolate.run(() => _fit(source));
    if (fitted == null) throw HostError('den.fs.image: cannot decode $path');
    final (bytes, kind, width, height) = fitted;
    final id = '${sha256.convert(bytes)}.$kind';
    final copy = _file(id);
    if (!await copy.exists()) {
      await copy.parent.create(recursive: true);
      // A cut copy must never stand under the final name.
      final part = File('${copy.path}.$pid.part');
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(copy.path);
    }
    return {'id': id, 'media_type': _mediaType(kind), 'bytes': bytes.length, 'width': width, 'height': height};
  }

  /// [body], a JSON text, with each `den-image:<id>` replaced by the base64 bytes of that image.
  Future<String> fill(String body) async {
    if (!body.contains('den-image:')) return body;
    final data = <String, String>{};
    for (final match in _marker.allMatches(body)) {
      final id = match[1]!;
      if (data.containsKey(id)) continue;
      try {
        data[id] = base64.encode(await _file(id).readAsBytes());
      } on FileSystemException {
        throw HostError('den.http: the image $id is missing: ${_file(id).path}');
      }
    }
    return body.replaceAllMapped(_marker, (match) => data[match[1]]!);
  }
}

/// The valid image references in [value], the `images` of a tool result.
List<Map<String, Object?>> imageReferences(Object? value) => [
  if (value is List)
    for (final image in value)
      if (image is Map && image['id'] is String && _id.hasMatch(image['id'] as String))
        {
          'id': image['id'],
          'media_type': _mediaType((image['id'] as String).split('.').last),
          if (image['bytes'] case final int bytes) 'bytes': bytes,
        },
];

String _mediaType(String kind) => 'image/${kind == 'jpg' ? 'jpeg' : kind}';

Future<String?> _kindOf(File file) async {
  try {
    final head = BytesBuilder();
    await file.openRead(0, 12).forEach(head.add);
    return _kind(head.takeBytes());
  } on FileSystemException {
    return null;
  }
}

/// The image format that the first bytes of a file name, or null.
String? _kind(Uint8List head) {
  final text = latin1.decode(head.take(12).toList());
  if (text.startsWith('\x89PNG\r\n\x1a\n')) return 'png';
  if (text.startsWith('\xff\xd8\xff')) return 'jpg';
  if (text.startsWith('GIF87a') || text.startsWith('GIF89a')) return 'gif';
  if (text.length == 12 && text.startsWith('RIFF') && text.endsWith('WEBP')) return 'webp';
  return null;
}

/// The size that the header of [source] gives, without decoding the pixels. Null when it cannot be read.
img.DecodeInfo? _sizeOf(Uint8List source) {
  try {
    return img.findDecoderForData(source)?.startDecode(source);
  } catch (_) {
    return null; // As in [_fit], which then reports the broken file.
  }
}

/// [source] as it is when it is within the limits, else scaled down: its
/// bytes, format and size. Null when it cannot be decoded.
(Uint8List, String, int, int)? _fit(Uint8List source) {
  final img.Image? image;
  try {
    image = img.decodeImage(source);
  } catch (_) {
    return null; // The decoders throw many types on a broken file.
  }
  if (image == null) return null;
  final kind = _kind(source)!;
  // The decoder fills in the missing part of a cut JPEG; an API may refuse it. So it is written anew.
  final cut = kind == 'jpg' && !(source[source.length - 2] == 0xff && source.last == 0xd9);
  if (image.width <= _maxSide && image.height <= _maxSide && source.length <= _maxBytes && !cut) {
    return (source, kind, image.width, image.height);
  }
  final upright = img.bakeOrientation(image.frames.first);
  for (var side = _maxSide; ; side = side * 3 ~/ 4) {
    final wide = upright.width >= upright.height;
    final small = upright.width <= side && upright.height <= side
        ? upright
        : img.copyResize(
            upright,
            width: wide ? side : null,
            height: wide ? null : side,
            interpolation: img.Interpolation.average,
          );
    final png = img.encodePng(small);
    if (png.length <= _maxBytes) return (png, 'png', small.width, small.height);
    final jpg = img.encodeJpg(small, quality: 85);
    if (jpg.length <= _maxBytes) return (jpg, 'jpg', small.width, small.height);
  }
}
