import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'modules_test.dart' show modules, run, startError;
import 'reload_test.dart' show reload;
import 'support/harness.dart';

/// Writes the collection [name] with [extensions] (each `init.lua` by directory) and more [files].
/// Returns its root.
String collection(
  Harness h,
  String name, {
  required Map<String, String> extensions,
  Map<String, String> files = const {},
}) {
  final root = '${h.root.path}/$name';
  modules(root, {
    'collection.json': jsonEncode({'extensions': extensions.keys.toList()}),
    for (final MapEntry(key: extension, value: source) in extensions.entries) ...{
      '$extension/extension.json': jsonEncode({'name': extension}),
      '$extension/init.lua': source,
    },
    ...files,
  });
  return root;
}

/// Why den does not start with the extension in [dir].
Future<String> refused(Harness h, String dir) async {
  final (code, _, err) = await h.cli(['--provider', 'echo', '-e', dir, '-p', 'hi']);
  expect(code, 1);
  return err;
}

void main() {
  test('require looks in the extension first, then in lib/ of its collection', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'den.command("a", function() return require("own") .. " " .. require("text.cut") end)'},
      files: {
        'a/own.lua': 'return "own of a"',
        'lib/own.lua': 'return "own of lib"',
        'lib/text/cut.lua': 'return "cut of lib"',
      },
    );
    expect(await run(await h.core(extensions: ['$root/a']), 'a'), 'own of a cut of lib');
  });

  test('the shared modules are found from any form of the path, also through a link', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'den.command("a", function() return require("cut") end)'},
      files: {'lib/cut.lua': 'return "cut"'},
    );
    final link = Link('${h.root.path}/link')..createSync('$root/a');
    for (final dir in ['$root/a/', '$root/lib/../a', link.path]) {
      expect(await run(await h.core(extensions: [dir]), 'a'), 'cut', reason: dir);
    }
  }, testOn: '!windows');

  test('/reload reads the shared modules again', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'den.command("a", function() return require("cut") end)'},
      files: {'lib/cut.lua': 'return "one"'},
    );
    final core = await h.core(extensions: ['$root/a']);
    modules(root, {'lib/cut.lua': 'return "two"'});
    await reload(core);
    expect(await run(core, 'a'), 'two');
  });

  test('each extension has its own state of a shared module', () async {
    final h = Harness.create();
    String count(String name) =>
        '''
      local state = require("state")
      state.n = state.n + 1
      den.command("$name", function() return tostring(state.n) end)
    ''';
    final root = collection(
      h,
      'tools',
      extensions: {'a': count('a'), 'b': count('b')},
      files: {'lib/state.lua': 'return { n = 0 }'},
    );
    final core = await h.core(extensions: ['$root/a', '$root/b']);
    expect([await run(core, 'a'), await run(core, 'b')], ['1', '1']);
  });

  test('an extension cannot load a module of another extension or another collection', () async {
    final h = Harness.create();
    const find = '''
      den.command("find", function()
        local found = {}
        for _, name in ipairs({ "secret", "b.secret", "lib.shared", "far", "init" }) do
          if pcall(require, name) then found[#found + 1] = name end
        end
        return "found: " .. table.concat(found, " ")
      end)
    ''';
    final root = collection(
      h,
      'tools',
      extensions: {'a': find, 'b': ''},
      files: {'b/secret.lua': 'return 1', 'lib/shared.lua': 'return 1', 'lib/init.lua': 'return 1'},
    );
    final other = collection(h, 'others', extensions: {'c': ''}, files: {'lib/far.lua': 'return 1'});
    final core = await h.core(extensions: ['$root/a', '$root/b', '$other/c']);
    expect(await run(core, 'find'), 'found: ');
  });

  test('a directory that collection.json does not name gets no shared modules', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': ''},
      files: {'b/extension.json': '{"name": "b"}', 'b/init.lua': 'require("cut")', 'lib/cut.lua': 'return 1'},
    );
    expect(await startError(h, '$root/b'), allOf(contains('no module "cut"'), contains('collection')));
  });

  test('an error in a shared module names its file in lib/', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'require("text.cut")'},
      files: {'lib/text/cut.lua': '\nerror("no scissors")'},
    );
    expect(await startError(h, '$root/a'), contains('lib/text/cut.lua:2: no scissors'));
  });

  test('a shared module cannot replace a den module', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'den.command("kind", function() return type(require("den.paths")) end)'},
      files: {'lib/den/paths.lua': 'return "mine"'},
    );
    expect(await run(await h.core(extensions: ['$root/a']), 'kind'), 'table');
  });

  test('a wrong collection.json gives an error that names the file', () async {
    final h = Harness.create();
    final root = collection(h, 'tools', extensions: {'a': ''}, files: {'lib/cut.lua': ''});
    modules(h.root.path, {'outside/extension.json': '{"name": "outside"}', 'outside/init.lua': ''});
    final file = File('$root/collection.json');
    for (final (content, problem) in [
      ('{', 'no JSON'),
      ('[]', '"extensions"'),
      ('{}', '"extensions"'),
      ('{"extensions": "a"}', '"extensions"'),
      ('{"extensions": []}', '"extensions"'),
      ('{"extensions": ["a", 7]}', '7'),
      ('{"extensions": ["a", "a"]}', 'twice'),
      ('{"extensions": ["a", "gone"]}', '"gone"'),
      ('{"extensions": ["a", "collection.json"]}', '"collection.json"'),
      ('{"extensions": ["a", "lib"]}', '"lib"'),
      ('{"extensions": ["a", "Lib"]}', '"Lib"'),
      ('{"extensions": ["a", ""]}', '""'),
      ('{"extensions": ["a", "."]}', '"."'),
      ('{"extensions": ["a", ".."]}', '".."'),
      ('{"extensions": ["a", "../outside"]}', '"../outside"'),
      (r'{"extensions": ["a", "..\\outside"]}', r'"..\\outside"'),
      ('{"extensions": ["a", "a/../../outside"]}', '"a/../../outside"'),
      (
        jsonEncode({
          'extensions': ['a', '${h.root.path}/outside'],
        }),
        'outside',
      ),
      ('{"extensions": ["a", "C:"]}', '"C:"'),
    ]) {
      file.writeAsStringSync(content);
      expect(await refused(h, '$root/a'), allOf(contains('collection.json'), contains(problem)), reason: content);
    }
  });

  test('a link in a collection cannot lead outside', () async {
    final h = Harness.create();
    final root = collection(h, 'tools', extensions: {'a': ''});
    modules(h.root.path, {
      'outside/extension.json': '{"name": "outside"}',
      'outside/init.lua': '',
      'outside/cut.lua': 'return 1',
    });
    final lib = Link('$root/lib')..createSync('${h.root.path}/outside');
    expect(await refused(h, '$root/a'), allOf(contains('collection.json'), contains('lib')));

    lib.deleteSync();
    Link('$root/b').createSync('${h.root.path}/outside');
    File('$root/collection.json').writeAsStringSync('{"extensions": ["a", "b"]}');
    expect(await refused(h, '$root/a'), allOf(contains('collection.json'), contains('"b"')));
  }, testOn: '!windows');

  test('the root of a collection is no extension', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': '', 'b': ''},
      files: {'extension.json': '{"name": "root"}', 'init.lua': ''},
    );
    expect(await refused(h, root), allOf(contains('is a collection'), contains('a, b')));
  });

  test('an extension of a collection that is installed from its directory has the shared modules', () async {
    final h = Harness.create();
    final root = collection(
      h,
      'tools',
      extensions: {'a': 'den.command("a", function() return require("cut") end)'},
      files: {'lib/cut.lua': 'return "cut"'},
    );
    expect((await h.cli(['install', '$root/a', '--yes'])).$1, 0);
    expect(await run(await h.core(), 'a'), 'cut');

    // A collection that breaks later stops only its own extensions.
    File('$root/collection.json').writeAsStringSync('{');
    expect((await h.core()).info['warnings'], [allOf(contains('"a" is not loaded'), contains('collection.json'))]);
  });
}
