import 'dart:convert';
import 'dart:io';

import 'modules.dart';

/// Several extensions in one directory, with modules that they share (ADR 0021). `collection.json` in [root] is
/// `{"extensions": ["<directory>", ...]}`, and the shared modules are in `lib/` beside it.
/// tool/bundle.dart uses this file too, so it must not import bundled.g.dart.
class Collection {
  final String root;

  /// The directories of the extensions, as `collection.json` names them.
  final List<String> directories;

  Collection._(this.root, this.directories);

  /// The collection in [root]; null when it has no `collection.json`.
  ///
  /// A collection comes from someone else, so no directory may lead outside of it: each is a plain name of a
  /// directory in [root], and no link.
  static Collection? at(String root) {
    final file = File(_inside(root, 'collection.json'));
    if (!file.existsSync()) return null;
    Never wrong(String problem) => throw CollectionError('${file.path}: $problem');

    final Object? json;
    try {
      json = jsonDecode(file.readAsStringSync());
    } on FormatException catch (e) {
      wrong('it is no JSON: ${e.message}');
    }
    final names = json is Map ? json['extensions'] : null;
    if (names is! List || names.isEmpty) wrong('"extensions" must be a list of directories');
    final directories = <String>[];
    for (final name in names) {
      final shown = jsonEncode(name);
      if (name is! String || !_directoryName.hasMatch(name)) {
        wrong('$shown is no name of a directory beside it (letters, digits, "-" and "_")');
      }
      if (name.toLowerCase() == 'lib') wrong('$shown is the place of the shared modules, not an extension');
      if (directories.contains(name)) wrong('it names $shown twice');
      if (_typeOf(root, name) != FileSystemEntityType.directory) wrong('$shown is no directory beside it');
      directories.add(name);
    }
    final lib = _typeOf(root, 'lib');
    if (lib != FileSystemEntityType.directory && lib != FileSystemEntityType.notFound) {
      wrong('"lib" beside it must be a directory, not a link or a file');
    }
    return Collection._(root, directories);
  }

  /// The collection that names the extension in [dir]; null when there is none.
  static Collection? of(String dir) {
    // The real path: `.` has no parent by its text, and a link can stand anywhere.
    final real = Directory(dir).resolveSymbolicLinksSync();
    final collection = at(Directory(real).parent.path);
    final named = collection?.paths.any((path) => FileSystemEntity.identicalSync(path, real)) ?? false;
    return named ? collection : null;
  }

  /// The path of each of [directories].
  List<String> get paths => [for (final name in directories) _inside(root, name)];

  /// The text of each shared module, by the name that `require` takes.
  Map<String, String> readShared() {
    final lib = _inside(root, 'lib');
    return Directory(lib).existsSync() ? readModules(lib) : const {};
  }
}

/// A `collection.json` that is wrong, or a collection in the place of an extension.
class CollectionError implements Exception {
  final String message;
  CollectionError(this.message);
  @override
  String toString() => message;
}

/// No separator, no `..` and no drive, on any system.
final _directoryName = RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_-]*$');

String _inside(String root, String name) => '$root${Platform.pathSeparator}$name';

FileSystemEntityType _typeOf(String root, String name) =>
    FileSystemEntity.typeSync(_inside(root, name), followLinks: false);
