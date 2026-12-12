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
}
