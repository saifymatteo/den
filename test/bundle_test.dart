import 'dart:io';

import 'package:den/src/bundled.g.dart';
import 'package:den/src/core/extensions.dart' show ExtensionSource;
import 'package:test/test.dart';

import '../tool/bundle.dart' show generate;
import 'collection_test.dart' show collection;
import 'support/harness.dart';

void main() {
  test('the binary embeds the current Lua sources (else run: dart run tool/bundle.dart)', () {
    expect(prelude, File('lib/src/lua/prelude.lua').readAsStringSync());
    final onDisk = {
      for (final dir in Directory('extensions').listSync().whereType<Directory>())
        if (!dir.path.endsWith('${Platform.pathSeparator}lib')) // The shared modules.
          File('${dir.path}/extension.json').readAsStringSync(): File('${dir.path}/init.lua').readAsStringSync(),
    };
    expect(bundledExtensions, onDisk);
  });

  test('the binary embeds the current changelog (else run: dart run tool/bundle.dart)', () {
    expect(denChangelog, File('CHANGELOG.md').readAsStringSync());
  });

  test('the binary embeds the current test runner (else run: dart run tool/bundle.dart)', () {
    expect(testRunner, File('lib/src/lua/test.lua').readAsStringSync());
  });

  test('the binary embeds the current den modules (else run: dart run tool/bundle.dart)', () {
    expect(denModules, {
      for (final file in Directory('lib/src/lua/den').listSync().whereType<File>())
        'den.${file.uri.pathSegments.last.replaceFirst('.lua', '')}': file.readAsStringSync(),
    });
  });

  test('the binary embeds the current types for editors (else run: dart run tool/bundle.dart)', () {
    final root = Directory('lib/src/lua/types');
    expect(editorTypes, {
      for (final file in root.listSync(recursive: true).whereType<File>())
        file.uri.path.split('types/').last: file.readAsStringSync(),
    });
  });

  test('the binary embeds every other Lua file of the bundled extensions (else run: dart run tool/bundle.dart)', () {
    final onDisk = {
      for (final file in Directory('extensions').listSync(recursive: true).whereType<File>())
        if (file.uri.pathSegments.sublist(1) case [
          final extension,
          ...final path,
        ] when extension != 'lib' && path.isNotEmpty && path.last.endsWith('.lua') && path.join('/') != 'init.lua')
          '$extension: ${path.join('.')}': file.readAsStringSync(),
    };
    expect({
      for (final MapEntry(key: extension, value: modules) in bundledModules.entries)
        for (final MapEntry(key: name, value: source) in modules.entries) '$extension: $name.lua': source,
    }, onDisk);
  });

  test('each bundled extension has the current shared modules (else run: dart run tool/bundle.dart)', () {
    final lib = Directory('extensions/lib');
    final onDisk = {
      if (lib.existsSync())
        for (final file in lib.listSync(recursive: true).whereType<File>())
          file.uri.pathSegments.sublist(2).join('.'): file.readAsStringSync(),
    };
    for (final extension in ExtensionSource.bundled()) {
      expect(
        {for (final MapEntry(key: name, value: source) in extension.shared.entries) '$name.lua': source},
        onDisk,
        reason: extension.manifest.name,
      );
    }
  });

  test('the bundle has the shared modules of the collection apart from its extensions', () {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'b': 'return "b"', 'a': 'return "a"'},
      files: {'a/own.lua': 'return 1', 'lib/text/cut.lua': 'return 2'},
    );
    final bundle = generate(root);
    expect(bundle, contains(r'const bundledShared = <String, String>{"text.cut":"return 2"};'));
    expect(bundle, contains(r'"a": {"own":"return 1"},'));
    expect(bundle.indexOf(r'"return \"a\""'), lessThan(bundle.indexOf(r'"return \"b\""')), reason: 'the load order');
  });
}
