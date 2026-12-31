import 'dart:convert';
import 'dart:io';

import 'package:den/src/release_notes.dart';
import 'package:test/test.dart';

import 'collection_test.dart' show collection;
import 'extension_commands_test.dart' show commit, loadedCommands, settings, updateWithoutFiles;
import 'modules_test.dart' show modules, run;
import 'reload_test.dart' show reload;
import 'support/harness.dart';

/// Commits the collection `tools` with [extensions]: the capabilities of each. The command of each has its name
/// and returns [text], which is in a shared module. Returns the git source.
String publish(
  Harness h,
  Map<String, List<String>> extensions, {
  String text = 'one',
  Map<String, String> files = const {},
}) {
  final root = Directory('${h.root.path}/tools');
  if (root.existsSync()) {
    for (final entry in root.listSync().where((e) => !e.path.endsWith('.git'))) {
      entry.deleteSync(recursive: true);
    }
  } else {
    root.createSync();
    runGit(root.path, ['init', '--quiet']);
  }
  collection(
    h,
    'tools',
    extensions: {
      for (final name in extensions.keys) name: 'den.command("$name", function() return require("text") end)',
    },
    files: {
      'lib/text.lua': 'return "$text"',
      for (final MapEntry(key: name, value: capabilities) in extensions.entries)
        '$name/extension.json': jsonEncode({'name': name, 'capabilities': capabilities}),
      ...files,
    },
  );
  runGit(root.path, ['add', '-A']);
  runGit(root.path, ['commit', '--quiet', '--allow-empty', '-m', text]);
  return Uri.file(root.path).toString();
}

List<Object?> installed(Harness h) => settings(h)['extensions'] as List;

/// What is in the directory of the installed extensions.
List<String> checkouts(Harness h) => [
  for (final entry in Directory('${h.dataDir}/extensions').listSync())
    entry.uri.pathSegments.lastWhere((segment) => segment.isNotEmpty),
];

void main() {
  late Harness h;
  setUp(() => h = Harness.create());

  /// The text of each command of [names] in a new den; null when it has no such command.
  Future<List<Object?>> texts(List<String> names) async {
    final core = await h.core();
    return [for (final name in names) core.registry.commands.containsKey(name) ? await run(core, name) : null];
  }

  group('install', () {
    test('adds all extensions after one yes that shows the capabilities of each', () async {
      final source = publish(h, {
        'a': ['proc'],
        'b': ['http', 'env'],
        'c': [],
      });
      final (noCode, question, _) = await h.cli(['install', source], answer: false);
      expect(noCode, 1);
      expect(question, matches(RegExp(r'^a$.*\(proc\).*^b$.*\(http\).*\(env\).*^c$', multiLine: true, dotAll: true)));
      expect(File('${h.dataDir}/settings.json').existsSync(), isFalse);
      expect(checkouts(h), isEmpty);
      expect((await h.cli(['install', source])).$3, contains('--yes'));

      expect((await h.cli(['install', source], answer: true)).$1, 0);
      expect(installed(h), [source], reason: 'one item for the whole collection');
      expect(checkouts(h), hasLength(1));
      expect(await texts(['a', 'b', 'c']), ['one', 'one', 'one']);
      expect((await h.cli(['list'])).$2, matches(RegExp('^b +on +${RegExp.escape(source)}\$', multiLine: true)));
    });

    test('adds only the named ones, and a later one moves the first to the same commit', () async {
      final source = publish(h, {'a': [], 'b': [], 'c': []});
      final (_, question, _) = await h.cli(['install', source, 'a', 'b'], answer: true);
      expect(question, isNot(matches(RegExp(r'^c$', multiLine: true))));
      final (_, same, _) = await h.cli(['install', source, 'c'], answer: false);
      expect(same, isNot(contains('also updates')), reason: 'the commit is the same');
      expect(await texts(['a', 'b', 'c']), ['one', 'one', null]);

      publish(h, {'a': [], 'b': [], 'c': []}, text: 'two');
      final (code, out, _) = await h.cli(['install', source, 'c'], answer: true);
      expect(code, 0);
      expect(out, contains('It also updates a, b'));
      expect(checkouts(h), hasLength(1));
      expect(await texts(['a', 'b', 'c']), ['two', 'two', 'two']);
    });

    test('asks when the update of another one that comes along wants more access', () async {
      final source = publish(h, {'a': [], 'b': []});
      await h.cli(['install', source, 'a', '--yes']);
      publish(h, {
        'a': ['http'],
        'b': [],
      }, text: 'two');
      final (code, out, _) = await h.cli(['install', source, 'b'], answer: false);
      expect(code, 1);
      expect(out, allOf(contains('a wants more access'), contains('(http)')));
      expect(await texts(['a', 'b']), ['one', null]);

      await h.cli(['install', source, 'b'], answer: true);
      expect(await texts(['a', 'b']), ['two', 'two']);
    });

    test('an unknown name installs nothing and lists the names', () async {
      final source = publish(h, {'a': [], 'b': []});
      final (code, _, err) = await h.cli(['install', source, 'a', 'nope', '--yes']);
      expect(code, 1);
      expect(err, allOf(contains('"nope"'), contains('a, b')));
      expect(File('${h.dataDir}/settings.json').existsSync(), isFalse);
      expect(checkouts(h), isEmpty);

      final single = commit(h, 'x');
      expect((await h.cli(['install', single, 'nope', '--yes'])).$3, contains('mine'));
      expect((await h.cli(['install', single, 'mine', '--yes'])).$1, 0);
    });

    test('warns about a name that a bundled or another installed extension has', () async {
      await h.cli(['install', commit(h, 'x', name: 'a'), '--yes']);
      final source = publish(h, {'a': [], 'skills': [], 'c': []});
      final (_, out, _) = await h.cli(['install', source], answer: true);
      expect(out, allOf(contains('replaces the bundled "skills"'), contains('/repo')));
      expect('⚠'.allMatches(out), hasLength(2));
      expect(checkouts(h), hasLength(1), reason: 'the old files of "a" go');
      expect(await texts(['a', 'skills', 'c']), ['one', 'one', 'one']);

      // Back to the first one: the others of the collection stay.
      await h.cli(['install', commit(h, 'y', name: 'a'), '--yes']);
      expect(await loadedCommands(h), containsAll(['y', 'skills', 'c']));
    });

    test('one broken extension stops the install of all, but not of the others', () async {
      final source = publish(h, {
        'a': [],
        'b': ['root'],
      });
      expect((await h.cli(['install', source, '--yes'])).$3, allOf(contains('b: '), contains('["root"]')));
      expect((await h.cli(['install', source, 'b', '--yes'])).$3, contains('["root"]'));
      expect((await h.cli(['install', source, 'a', '--yes'])).$1, 0);
      expect(await texts(['a']), ['one']);
    });

    test('refuses two extensions with one name, and a wrong collection.json', () async {
      final source = publish(h, {'a': [], 'b': []}, files: {'b/extension.json': '{"name": "a"}'});
      expect((await h.cli(['install', source, '--yes'])).$3, allOf(contains('"a"'), contains('two')));
      publish(h, {'a': []}, files: {'collection.json': '{'});
      expect((await h.cli(['install', source, '--yes'])).$3, contains('collection.json'));
      expect(checkouts(h), isEmpty);
    });

    test('a collection in a directory loads in place, by the names in the manifests', () async {
      final root = collection(
        h,
        'local',
        extensions: {'dir-a': 'den.command("a", function() return require("text") end)', 'b': ''},
        files: {'lib/text.lua': 'return "one"', 'dir-a/extension.json': '{"name": "a"}'},
      );
      expect((await h.cli(['install', root, 'a', '--yes'])).$1, 0);
      expect(await texts(['a']), ['one']);
      modules(root, {'lib/text.lua': 'return "two"'});
      expect(await texts(['a']), ['two']);

      await h.cli(['remove', 'a']);
      expect(File('$root/dir-a/init.lua').existsSync(), isTrue);
    });
  });

  test('remove keeps the others, and the last one takes the files with it', () async {
    await h.cli([
      'install',
      publish(h, {'a': [], 'b': []}),
      '--yes',
    ]);
    expect((await h.cli(['remove', 'a'])).$1, 0);
    expect(await texts(['a', 'b']), [null, 'one']);
    expect(checkouts(h), hasLength(1));
    expect((await h.cli(['remove', 'b'])).$1, 0);
    expect(checkouts(h), isEmpty);
  });

  test('/extensions turns each one on or off', () async {
    await h.cli([
      'install',
      publish(h, {'a': [], 'b': []}),
      '--yes',
    ]);
    final core = await h.core();
    Future<Iterable<String>> turn(Map<String, bool> set) async {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'extensions', 'set': set});
      await done;
      return core.registry.commands.keys;
    }

    expect(await turn({'a': false}), allOf(contains('b'), isNot(contains('a'))));
    expect(await turn({'a': true, 'b': false}), allOf(contains('a'), isNot(contains('b'))));
  });

  test('the changelog of each extension shows after an update', () async {
    Map<String, String> release(String version) => {
      for (final name in ['a', 'b']) ...{
        '$name/extension.json': jsonEncode({'name': name, 'version': version}),
        '$name/CHANGELOG.md': '## 1.1.0\n\n- new in $name\n\n## 1.0.0\n\n- first\n',
      },
    };
    ReleaseNotes start() => ReleaseNotes.open(h.dataDir, Directory('${h.root.path}/no-den'));
    await h.cli([
      'install',
      publish(h, {'a': [], 'b': []}, files: release('1.0.0')),
      '--yes',
    ]);
    expect(start().news, isEmpty);
    publish(h, {'a': [], 'b': []}, files: release('1.1.0'));
    expect((await h.cli(['update', '--extensions'])).$1, 0);
    final notes = start();
    expect(notes.news.map((n) => n.title), ['Updated a to 1.1.0', 'Updated b to 1.1.0']);
    expect(notes.news.last.text, allOf(contains('new in b'), isNot(contains('first'))));
    expect(notes.of('a'), contains('first'));
  });

  group('update', () {
    test('moves all installed ones to one commit, names new ones and installs none', () async {
      await h.cli([
        'install',
        publish(h, {'a': [], 'b': [], 'left': []}),
        'a',
        'b',
        '--yes',
      ]);
      final (_, same, _) = await h.cli(['update', '--extensions']);
      expect(same, allOf(contains('a: up to date'), contains('b: up to date'), isNot(contains('left'))));

      publish(h, {'a': [], 'b': [], 'left': [], 'fresh': []}, text: 'two');
      final (code, out, _) = await h.cli(['update', 'a']);
      expect(code, 0);
      expect(out, allOf(contains('a: updated'), contains('b: updated'), isNot(contains('left'))));
      expect(out, matches(RegExp(r'den install \S+ fresh')));
      expect(await texts(['a', 'b', 'fresh', 'left']), ['two', 'two', null, null]);
      expect(checkouts(h), hasLength(1));
      expect((await h.cli(['update', 'b'])).$2, isNot(contains('fresh')));
    });

    test('a no to the new access of one keeps all at the old commit', () async {
      await h.cli([
        'install',
        publish(h, {'a': [], 'b': []}),
        '--yes',
      ]);
      final before = settings(h);
      publish(h, {
        'a': ['http'],
        'b': [],
      }, text: 'two');
      final (code, out, _) = await h.cli(['update', '--extensions'], answer: false);
      expect(code, 1);
      expect(out, allOf(contains('a wants more access'), contains('(http)'), isNot(contains('b wants'))));
      expect(settings(h), before);
      expect((await h.cli(['update', 'b'])).$3, contains('--yes'));
      expect(await texts(['a', 'b']), ['one', 'one']);

      expect((await h.cli(['update', 'b'], answer: true)).$1, 0);
      expect(await texts(['a', 'b']), ['two', 'two']);
    });

    test('an extension that left the collection stops the update when the settings name it', () async {
      final source = publish(h, {'a': [], 'b': []});
      await h.cli(['install', source, 'a', 'b', '--yes']);
      publish(h, {'b': []}, text: 'two');
      final (code, _, err) = await h.cli(['update', '--extensions', '--yes']);
      expect(code, 1);
      expect(err, contains('den remove a'));
      expect(await texts(['a', 'b']), ['one', 'one']);

      await h.cli(['remove', 'a']);
      expect(installed(h), ['$source:b']);
      expect((await h.cli(['update', '--extensions'])).$1, 0);
      expect(await texts(['a', 'b']), [null, 'two']);
    });

    test('of a whole collection asks about a new extension, and names one that left', () async {
      final source = publish(h, {'a': [], 'b': []});
      await h.cli(['install', source, '--yes']);
      publish(h, {'b': [], 'c': []}, text: 'two');
      final (noCode, question, _) = await h.cli(['update', 'b'], answer: false);
      expect(noCode, 1);
      expect(question, contains('c is new in the collection'));
      expect(await texts(['a', 'b', 'c']), ['one', 'one', null]);

      final (code, out, _) = await h.cli(['update', 'b'], answer: true);
      expect(code, 0);
      expect(out, contains('a: no longer in the collection'));
      expect(await texts(['a', 'b', 'c']), [null, 'two', 'two']);
      expect(installed(h), [source]);
    });

    test('that fails halfway keeps the old state of all', () async {
      await h.cli([
        'install',
        publish(h, {'a': [], 'b': []}),
        '--yes',
      ]);
      final before = settings(h);
      publish(h, {
        'a': [],
        'b': ['http'],
      }, text: 'two');
      expect(await updateWithoutFiles(h, 'a'), 1);
      expect(settings(h), before);
      expect(await texts(['a', 'b']), ['one', 'one']);
      expect(checkouts(h), hasLength(1));
    });

    test('follows an extension to another directory, and fetches missing files', () async {
      await h.cli([
        'install',
        publish(h, {'a': []}),
        '--yes',
      ]);
      publish(h, {'moved': []}, files: {'moved/extension.json': '{"name": "a"}'}, text: 'two');
      expect((await h.cli(['update', 'a'])).$1, 0);
      expect(await texts(['moved']), ['two']);

      Directory('${h.dataDir}/extensions').deleteSync(recursive: true);
      // Without the files, den knows only the name of the repository.
      expect((await h.core()).log.warnings, [contains('run den update tools')]);
      expect((await h.cli(['update', '--extensions'])).$1, 0);
      expect(await texts(['moved']), ['two']);
    });

    test('takes a repository that became a collection, after a yes for what is new', () async {
      final source = publish(h, {'a': [], 'b': []});
      final root = '${h.root.path}/tools';
      runGit(root, ['rm', '-r', '--quiet', '.']);
      modules(root, {'extension.json': '{"name": "a"}', 'init.lua': 'den.command("a", function() return "old" end)'});
      runGit(root, ['add', '-A']);
      runGit(root, ['commit', '--quiet', '-m', 'old']);
      await h.cli(['install', source, '--yes']);
      expect(await texts(['a']), ['old']);

      publish(h, {'a': [], 'b': []}, text: 'new');
      expect((await h.cli(['update', 'a'], answer: false)).$2, contains('b is new in the collection'));
      expect(await texts(['a']), ['old']);
      expect((await h.cli(['update', 'a'], answer: true)).$1, 0);
      expect(await texts(['a', 'b']), ['new', 'new']);
      expect(checkouts(h), hasLength(1));
    });
  });

  test('`<source>:<directory>` installs one extension, and a whole collection takes its place', () async {
    final source = publish(h, {'a': [], 'b': [], 'c': []});
    expect((await h.cli(['install', '$source:b', '--yes'])).$1, 0);
    expect(installed(h), ['$source:b']);
    expect(await texts(['a', 'b']), [null, 'one']);
    expect((await h.cli(['install', '$source:nope', '--yes'])).$3, contains('no extension "nope"'));

    await h.cli(['install', source, '--yes']);
    expect(installed(h), [source]);
    await h.cli(['install', '$source:a', '--yes']);
    expect(installed(h), [source], reason: 'it has that one already');

    // One of them goes: the others stay, each with an item of its own.
    await h.cli(['remove', 'b']);
    expect(installed(h), ['$source:a', '$source:c']);
    expect(await texts(['a', 'b', 'c']), ['one', null, 'one']);
  });

  test('an item written by hand works after an update, and two of one name give a warning', () async {
    final source = publish(h, {'a': [], 'b': []});
    final other = h.extension('a', 'den.command("other", function() end)');
    File('${h.dataDir}/settings.json').writeAsStringSync(
      jsonEncode({
        'extensions': ['$source:a', other],
      }),
    );
    expect((await h.core()).log.warnings.first, contains('run den update a'));
    expect((await h.cli(['update', 'a'])).$1, 0);
    final core = await h.core();
    expect(core.log.warnings, [contains('its name is taken by the one of $source')]);
    expect(core.registry.commands.keys, allOf(contains('a'), isNot(contains('b')), isNot(contains('other'))));
  });

  test('/reload in a running den takes an update', () async {
    final source = publish(h, {'a': []});
    await h.cli(['install', source, '--yes']);
    final core = await h.core();
    publish(h, {'a': []}, text: 'two');
    await h.cli(['update', 'a']);
    expect(await run(core, 'a'), 'one');
    await reload(core);
    expect(await run(core, 'a'), 'two');
  });
}
