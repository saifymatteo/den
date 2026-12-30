import 'dart:io';

import 'confine.dart';

/// The text of each Lua module under [dir], by the name that `require` takes: `text/cut.lua` is `text.cut`.
/// Leaves out the `init.lua` of [dir], names with a further dot (such as `.git`), links to directories, links to
/// files outside of [dir], because an extension of someone else must not make den read another file, and `test/`,
/// which is for [readTests]. tool/bundle.dart uses it too, so this file must not import bundled.g.dart.
Map<String, String> readModules(String dir) => _read(dir)..removeWhere((name, _) => name.startsWith(_tests));

/// The text of each Lua file under `test/` in [dir], by its module name such as `test.cut_test`. Only `den test`
/// loads them.
Map<String, String> readTests(String dir) => _read(dir)..removeWhere((name, _) => !name.startsWith(_tests));

const _tests = 'test.';

Map<String, String> _read(String dir) {
  final modules = <String, String>{};
  void add(Directory at, String prefix) {
    for (final entry in at.listSync(followLinks: false)) {
      final name = entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty);
      if (entry is Directory) {
        if (!name.contains('.')) add(entry, '$prefix$name.');
      } else if (name.endsWith('.lua') && FileSystemEntity.isFileSync(entry.path)) {
        if (entry is Link && confine(entry.absolute.path, dir) == null) continue;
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
