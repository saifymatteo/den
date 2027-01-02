import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// One line of a session file. [entry] is null when the line is no valid entry, such as one cut by a crash.
/// That of an image has no `data.data`: [readLineAt] gives the whole line.
typedef LogLine = ({int number, LinePlace place, Map<String, Object?>? entry});

/// Where a line is in its file, in bytes, without the line end.
typedef LinePlace = ({int start, int length});

const _newline = 0x0a;
const _windowSize = 256 * 1024;

/// More than the fields of an image entry before its data.
const _headSize = 512;

/// The start of an image entry, as the event log writes it. `bytes` tells how long the data is.
final _imageHead = RegExp(
  r'\{"id":"[^"]*","parent":(?:null|"[^"]*"),"type":"image","ts":"[^"]*",'
  r'"data":\{"id":"[^"]*","media_type":"[^"]*","bytes":(\d{1,12}),"data":"',
);
const _imageTail = '"}}';

final _json = json.fuse(utf8);

/// The lines of [file], without blank ones. Jumps over the data of images, so a session with many of them reads as
/// fast as one without. Moves the position of [file].
Iterable<LogLine> readLogLines(RandomAccessFile file) =>
    _scan(file).map((line) => (number: line.number, place: line.place, entry: _withoutImageData(_decode(line.bytes))));

/// The text of the session [file] with the `data` of each image empty. It decodes no entry, so it is fast, and a cut
/// line stays as it is.
String readWithoutImageData(File file) {
  final open = file.openSync();
  try {
    final text = StringBuffer();
    for (final (number: _, place: _, :bytes) in _scan(open)) {
      // The scan does not jump over an image that is cut.
      final image = _imageHeadOf(bytes);
      text.writeln(image == null ? utf8.decode(bytes, allowMalformed: true) : '${image[0]}$_imageTail');
    }
    return text.toString();
  } finally {
    open.closeSync();
  }
}

/// The lines of [file] as [readLogLines] gives them, not decoded. In the `bytes` of an image that it jumped over,
/// `data` is empty.
Iterable<({int number, LinePlace place, Uint8List bytes})> _scan(RandomAccessFile file) sync* {
  final size = file.lengthSync();
  var window = Uint8List(0);
  var windowStart = 0;
  void load(int start, int length) {
    window = _read(file, start, length);
    windowStart = start;
  }

  bool reaches(int end) => windowStart + window.length >= min(end, size);

  var start = 0;
  for (var number = 1; start < size; number++) {
    if (!reaches(start + _headSize)) load(start, _windowSize);
    final image = _imageAt(file, Uint8List.sublistView(window, start - windowStart), start);
    if (image != null) {
      yield (number: number, place: image.place, bytes: image.bytes);
      start += image.place.length + 1;
      continue;
    }
    var end = window.indexOf(_newline, start - windowStart);
    for (var length = 2 * _windowSize; end < 0 && !reaches(size); length *= 2) {
      load(start, length);
      end = window.indexOf(_newline);
    }
    final line = Uint8List.sublistView(window, start - windowStart, end < 0 ? window.length : end);
    final place = (start: start, length: line.length);
    if (!_isBlank(line)) yield (number: number, place: place, bytes: line);
    start += line.length + 1;
  }
}

/// The whole entry at [place] of [file]. Keeps the position of [file].
Map<String, Object?>? readLineAt(RandomAccessFile file, LinePlace place) {
  final position = file.positionSync();
  try {
    return _decode(_read(file, place.start, place.length));
  } finally {
    file.setPositionSync(position);
  }
}

/// How long the base64 text of [bytes] bytes is.
int _base64Length(int bytes) => (bytes + 2) ~/ 3 * 4;

Uint8List _read(RandomAccessFile file, int start, int length) => (file..setPositionSync(start)).readSync(length);

/// The image entry that starts at [start], where [ahead] holds the next bytes. Null for any other line, and for an
/// image whose data does not end where its size says: that line is read as all others.
({LinePlace place, Uint8List bytes})? _imageAt(RandomAccessFile file, Uint8List ahead, int start) {
  final head = _imageHeadOf(ahead);
  if (head == null) return null;
  final dataLength = _base64Length(int.parse(head[1]!));
  final tail = latin1.decode(_read(file, start + head.end + dataLength, _imageTail.length + 1));
  if (tail != '$_imageTail\n' && tail != _imageTail) return null;
  return (
    place: (start: start, length: head.end + dataLength + _imageTail.length),
    bytes: latin1.encode('${head[0]}$_imageTail'),
  );
}

Match? _imageHeadOf(Uint8List line) =>
    _imageHead.matchAsPrefix(latin1.decode(Uint8List.sublistView(line, 0, min(_headSize, line.length))));

Map<String, Object?>? _withoutImageData(Map<String, Object?>? entry) {
  if (entry case {'type': 'image', 'data': final Map<String, Object?> data}) data.remove('data');
  return entry;
}

bool _isBlank(Uint8List line) => line.every((byte) => byte == 0x20 || byte == 0x09 || byte == 0x0d);

Map<String, Object?>? _decode(List<int> line) {
  try {
    final value = _json.decode(line);
    return value is Map<String, Object?> && value['id'] is String && value['type'] is String ? value : null;
  } on FormatException {
    return null;
  }
}
