import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'den_test_test.dart' show denTest;
import 'guide_test.dart' show examples;
import 'modules_test.dart' show modules;
import 'support/harness.dart';

/// The text of each file under [dir], by its path with `/`.
Map<String, String> filesOf(String dir) => {
  for (final file in Directory(dir).listSync(recursive: true).whereType<File>())
    file.path.substring(dir.length + 1).replaceAll(r'\', '/'): file.readAsStringSync(),
};

const typeFiles = {
  '.types/den.lua',
  '.types/den/frontmatter.lua',
  '.types/den/mask.lua',
  '.types/den/paths.lua',
  '.types/den/sse.lua',
  '.types/den/test.lua',
  '.types/den/text.lua',
};

/// Expects that `den new` refuses [name] with a message that has [part], and changes nothing.
Future<void> refuses(Harness h, String name, String part) async {
  final before = filesOf(h.workDir);
  final (code, out, err) = await h.cli(['new', name]);
  expect((code, out), (1, ''), reason: name);
  expect(err, contains(part));
  expect(filesOf(h.workDir), before);
}

void main() {
  test('den new makes an extension that loads and passes its test', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': '1',
              'name': 'my-tool_2',
              'input': {'text': 'hi'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final (code, out, err) = await h.cli(['new', 'my-tool_2']);
    expect((code, err), (0, ''));
    expect(out, allOf(contains('den test ./my-tool_2'), contains('den --extension ./my-tool_2')));

    final dir = '${h.workDir}/my-tool_2';
    final (tested, report, _) = await denTest(dir);
    expect(tested, 0, reason: report);
    expect(report, contains('3 passed, 0 failed'));

    final core = await h.core(extensions: [dir]);
    expect(core.loaded.warnings, isEmpty);
    final result = core.messages.firstWhere((m) => m['type'] == 'tool_result');
    await prompt(core, 'shout');
    expect((await result)['content'], 'HI!');
  });

  test('den new shout makes the files that the guide shows, and the types', () async {
    final h = Harness.create();
    await h.cli(['new', 'shout']);
    final files = filesOf('${h.workDir}/shout');
    expect(files.keys.where((path) => path.startsWith('.types/')).toSet(), typeFiles);
    expect(files['.types/den.lua'], File('lib/src/lua/types/den.lua').readAsStringSync());
    expect(files['.types/den/paths.lua'], File('lib/src/lua/den/paths.lua').readAsStringSync());
    expect(files..removeWhere((path, _) => path.startsWith('.types/')), {
      for (final MapEntry(:key, :value) in examples().entries)
        if (key.startsWith('shout/')) key.substring('shout/'.length): value,
    });
  });

  test('den new refuses a bad name', () async {
    final h = Harness.create();
    for (final name in ['', 'Shout', 'my tool', '../up', 'a/b', r'a\b', '.', '.hidden', '_x', 'a.b', 'x\n']) {
      await refuses(h, name, 'bad extension name');
    }
    // Windows has no file or directory with these names.
    for (final name in ['con', 'prn', 'aux', 'nul', 'com1', 'lpt9']) {
      await refuses(h, name, 'Windows');
    }
    await refuses(h, 'bash', 'den has an extension "bash"');
    expect(Directory(h.workDir).listSync(), isEmpty);
    expect((await h.cli(['new', 'console'])).$1, 0);
  });

  test('den new without a name, or with two, shows the usage', () async {
    final h = Harness.create();
    expect((await h.cli(['new'])).$1, 64);
    expect((await h.cli(['new', 'a', 'b'])).$1, 64);
  });

  test('den new uses an empty directory, and nothing else that exists', () async {
    final h = Harness.create();
    Directory('${h.workDir}/empty').createSync();
    expect((await h.cli(['new', 'empty'])).$1, 0);

    await refuses(h, 'empty', 'is not empty');
    modules(h.workDir, {'mine/notes.txt': 'my notes', 'file': 'a file'});
    await refuses(h, 'mine', 'is not empty');
    await refuses(h, 'file', 'is no directory');
  });

  test('in a collection, den new puts the types at the root and keeps the files that are there', () async {
    final h = Harness.create();
    const own = {
      'collection.json': '{"extensions": ["old"]}',
      'old/extension.json': '{"name": "old"}',
      'old/init.lua': '',
      '.luarc.json': '{}',
      '.types/den.lua': '-- older',
    };
    modules(h.workDir, own);
    final (code, out, err) = await h.cli(['new', 'fresh']);
    expect((code, err), (0, ''));
    expect(out, contains('add "fresh" to "extensions" in collection.json'));

    final files = filesOf(h.workDir);
    expect(files.keys.toSet(), {
      ...own.keys,
      ...typeFiles,
      'fresh/extension.json',
      'fresh/init.lua',
      'fresh/test/fresh_test.lua',
    });
    own.forEach((path, text) => expect(files[path], text, reason: path));

    // It works before and after the author names it.
    expect((await denTest('${h.workDir}/fresh')).$1, 0);
    modules(h.workDir, {'collection.json': '{"extensions": ["old", "fresh"]}'});
    expect((await denTest(h.workDir)).$1, 0);

    await refuses(h, 'lib', 'shared modules');
  });
}
