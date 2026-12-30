import 'dart:io';

import 'package:den/src/bundled.g.dart';
import 'package:test/test.dart';

void main() {
  test('the binary embeds the current Lua sources (else run: dart run tool/bundle.dart)', () {
    expect(prelude, File('lib/src/lua/prelude.lua').readAsStringSync());
    final onDisk = {
      for (final dir in Directory('extensions').listSync().whereType<Directory>())
        File('${dir.path}/extension.json').readAsStringSync(): File('${dir.path}/init.lua').readAsStringSync(),
    };
    expect(bundledExtensions, onDisk);
  });

  test('the binary embeds the current den modules (else run: dart run tool/bundle.dart)', () {
    expect(denModules, {
      for (final file in Directory('lib/src/lua/den').listSync().whereType<File>())
        'den.${file.uri.pathSegments.last.replaceFirst('.lua', '')}': file.readAsStringSync(),
    });
  });

  test('the binary embeds every other Lua file of the bundled extensions (else run: dart run tool/bundle.dart)', () {
    final onDisk = {
      for (final file in Directory('extensions').listSync(recursive: true).whereType<File>())
        if (file.uri.pathSegments.sublist(1) case [
          final extension,
          ...final path,
        ] when path.last.endsWith('.lua') && path.join('/') != 'init.lua')
          '$extension: ${path.join('.')}': file.readAsStringSync(),
    };
    expect({
      for (final MapEntry(key: extension, value: modules) in bundledModules.entries)
        for (final MapEntry(key: name, value: source) in modules.entries) '$extension: $name.lua': source,
    }, onDisk);
  });
}
