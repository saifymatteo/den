import 'dart:io';

/// The text of each Lua module under [dir], by the name that `require` takes: `text/cut.lua` is `text.cut`.
/// Leaves out the `init.lua` of [dir], names with a further dot (such as `.git`), and links to directories,
/// which could lead anywhere. tool/bundle.dart uses it too, so this file must not import bundled.g.dart.
Map<String, String> readModules(String dir) {
  final modules = <String, String>{};
  void add(Directory at, String prefix) {
    for (final entry in at.listSync(followLinks: false)) {
      final name = entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);
      if (entry is Directory) {
        if (!name.contains('.')) add(entry, '$prefix$name.');
      } else if (name.endsWith('.lua') && FileSystemEntity.isFileSync(entry.path)) {
        final module = name.substring(0, name.length - '.lua'.length);
        if (!module.contains('.')) modules['$prefix$module'] = File(entry.path).readAsStringSync();
      }
    }
  }

  add(Directory(dir), '');
  modules.remove('init');
  // The order of a directory listing differs between systems.
  return {for (final name in modules.keys.toList()..sort()) name: modules[name]!};
}
