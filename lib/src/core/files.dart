import 'dart:convert';
import 'dart:io';

import '../lua/host.dart';
import 'confine.dart';
import 'log_lines.dart';

/// Serves `den.fs.read`. A relative path starts at [cwd], here and below.
Future<String> readFile(String cwd, Map<String, Object?> args) {
  final most = args['max_bytes'];
  if (most is! int? || most != null && most < 1) {
    throw HostError('den.fs.read: max_bytes must be a whole number above 0');
  }
  return _atPath('den.fs.read', cwd, args, (path) => most == null ? File(path).readAsString() : _start(path, most));
}

/// The text in the first [most] bytes of the file at [path], without a character that they cut.
Future<String> _start(String path, int most) async {
  // A read of a pipe can wait without an end.
  if (FileSystemEntity.typeSync(path) == FileSystemEntityType.pipe) throw FileSystemException('It is a pipe', path);
  final file = await File(path).open();
  try {
    final bytes = await file.read(most);
    final end = bytes.length < most ? bytes.length : _wholeCharacters(bytes);
    return utf8.decode(bytes.sublist(0, end));
  } on FormatException {
    throw FileSystemException('It is no UTF-8 text', path);
  } finally {
    await file.close();
  }
}

/// The length of [bytes] without the start of a UTF-8 character whose end is missing.
int _wholeCharacters(List<int> bytes) {
  for (var back = 1; back <= 3 && back <= bytes.length; back++) {
    final byte = bytes[bytes.length - back];
    if (byte & 0xc0 == 0x80) continue;
    final length = byte >= 0xf0
        ? 4
        : byte >= 0xe0
        ? 3
        : byte >= 0xc0
        ? 2
        : 1;
    return length > back ? bytes.length - back : bytes.length;
  }
  return bytes.length;
}

/// Serves `den.session.read`.
Future<String> readSession(String cwd, Map<String, Object?> args) =>
    _atPath('den.session.read', cwd, args, (path) async => readWithoutImageData(File(path)));

/// Serves `den.fs.list`.
Future<List<Object?>> listDirectory(String cwd, Map<String, Object?> args) =>
    _atPath('den.fs.list', cwd, args, (path) async {
      final names = {
        await for (final e in Directory(path).list())
          e.path.substring(e.parent.path.length).replaceFirst(RegExp(r'^[/\\]'), ''):
              // A link counts as what it points to.
              await FileSystemEntity.isDirectory(e.path) ? 'dir' : 'file',
      };
      return [
        for (final name in names.keys.toList()..sort()) {'name': name, 'type': names[name]},
      ];
    });

/// Serves `den.fs.write`.
Future<void> writeFile(String cwd, Map<String, Object?> args) => _atPath('den.fs.write', cwd, args, (path) async {
  final content = args['content'];
  if (content is! String) throw HostError('den.fs.write: content must be a string');
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsString(content, flush: true);
});

/// Runs [work] of the host function [name] with the absolute form of `args.path`. A failure names the path as given.
Future<T> _atPath<T>(String name, String cwd, Map<String, Object?> args, Future<T> Function(String path) work) async {
  final path = args['path'];
  if (path is! String) throw HostError('$name: path must be a string');
  try {
    return await work(resolvePath(path, cwd));
  } on FileSystemException catch (e) {
    throw HostError('$name: ${e.message}: $path${_reason(e)}');
  }
}

String _reason(FileSystemException e) => e.osError == null ? '' : ' (${e.osError!.message})';

/// Files that only the user can read, until den exits or reloads: those of `den.fs.temp`, in one directory for each
/// extension, and images.
class TempFiles {
  TempFiles(this._parent);

  /// Where the directories go.
  final String _parent;
  final _dirs = <Object, Directory>{};

  /// Serves `den.fs.temp`: writes a temp file of [ext] and returns its path.
  Future<String> write(LuaExtension ext, Map<String, Object?> args) async {
    final (name, content) = (args['name'], args['content']);
    if (name is! String || !RegExp(r'^\w[\w.-]*$').hasMatch(name)) {
      throw HostError('den.fs.temp: name must be a file name of letters, digits, ".", "_" and "-"');
    }
    if (content is! String) throw HostError('den.fs.temp: content must be a string');
    try {
      final file = fileOf(ext, name);
      await file.writeAsString(content, flush: true);
      return file.path;
    } on FileSystemException catch (e) {
      throw HostError('den.fs.temp: ${e.message}: ${e.path}${_reason(e)}');
    }
  }

  /// The place of the file [name] in the directory of [owner]. The directory is private before a file is in it, so no
  /// other user ever reaches the file, not even after a crash.
  File fileOf(Object owner, String name) {
    var dir = _dirs[owner];
    // The system may have cleaned up its temp directory since the last call.
    if (dir == null || !dir.existsSync()) {
      dir = Directory(_parent).createTempSync('den-');
      _makePrivate(dir);
      _dirs[owner] = dir;
    }
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  /// Lets only the user enter [dir]. createTemp makes it 0700 on macOS, but 0755 on Linux. The temp directory of
  /// Windows belongs to the user.
  static void _makePrivate(Directory dir) {
    if (Platform.isWindows) return;
    try {
      if (Process.runSync('chmod', ['700', dir.path]).exitCode == 0) return;
    } on ProcessException {
      // No chmod on PATH.
    }
    dir.deleteSync();
    throw FileSystemException('cannot make the directory private', dir.path);
  }

  Future<void> delete() async {
    for (final dir in _dirs.values) {
      // A file that something still holds (Windows) must not stop the exit.
      await dir.delete(recursive: true).then<void>((_) {}, onError: (_) {});
    }
  }
}
