import 'dart:io';

import 'package:test/test.dart';

import 'collection_test.dart' show collection;
import 'den_test_test.dart' show denTest;
import 'support/harness.dart';

void main() {
  test('the rewrite of a request passes its Lua tests in test/claude_code/, without a process', () async {
    // test/bundle_test.dart takes every Lua file under extensions/ for a module, so the tests join a copy.
    String read(String path) => File(path).readAsStringSync();
    final root = collection(
      Harness.create(),
      'bundled',
      extensions: {'claude-code': read('extensions/claude-code/init.lua')},
      files: {
        'claude-code/extension.json': read('extensions/claude-code/extension.json'),
        'claude-code/test/rewrite_test.lua': read('test/claude_code/rewrite_test.lua'),
        for (final (dir, to) in [('extensions/claude-code', 'claude-code'), ('extensions/lib', 'lib')])
          for (final file in Directory(dir).listSync().whereType<File>())
            if (file.path.endsWith('.lua')) '$to/${file.uri.pathSegments.last}': file.readAsStringSync(),
      },
    );

    final (code, out, err) = await denTest(root);

    expect(code, 0, reason: '$out$err');
    expect(out, contains('claude-code/test/rewrite_test.lua'));
  });
}
