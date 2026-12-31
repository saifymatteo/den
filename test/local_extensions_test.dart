import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'collection_test.dart' show collection;
import 'commands_test.dart' show commands;
import 'extension_commands_test.dart' show commit, loadedCommands, settings;
import 'reload_test.dart' show reload;
import 'support/harness.dart';

void main() {
  late Harness h;
  setUp(() => h = Harness.create());

  void write(String path, String text) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  /// Writes the extension [name] with the command /[name] into [dir].
  void put(String dir, String name, {List<String> capabilities = const []}) {
    write('$dir/extension.json', jsonEncode({'name': name, 'capabilities': capabilities}));
    write('$dir/init.lua', 'den.command("$name", function() end)');
  }

  void save(Map<String, Object?> json) => write('${h.dataDir}/settings.json', jsonEncode(json));

  group('the directory extensions', () {
    late String own;
    setUp(() => own = '${h.dataDir}/extensions');

    test('loads each extension, with its access, and /reload takes a new one', () async {
      put('$own/mine', 'mine', capabilities: ['proc']);
      write('$own/notes/todo.txt', 'no extension');
      final core = await h.core();
      expect((await commands(core)).keys, contains('mine'));
      expect(core.log.warnings, isEmpty);
      final loaded = (core.info['loaded'] as List).last as Map;
      expect(loaded['items'], contains(allOf(containsPair('name', 'mine'), containsPair('from', endsWith('mine')))));

      put('$own/late', 'late');
      await reload(core);
      expect((await commands(core)).keys, contains('late'));
    });

    test('loads the target of a link, and all extensions of a collection', () async {
      put('${h.root.path}/code/linked', 'linked');
      Directory(own).createSync();
      Link('$own/linked').createSync('${h.root.path}/code/linked');
      final root = collection(
        h,
        'tools',
        extensions: {'a': 'den.command(require("text"), function() end)', 'b': ''},
        files: {'lib/text.lua': 'return "shared"'},
      );
      Directory(root).renameSync('$own/tools');

      expect(await loadedCommands(h), containsAll(['linked', 'shared']));
    }, testOn: '!windows');

    test('can be turned off, by the settings and by --disable', () async {
      put('$own/mine', 'mine');
      expect((await commands(await h.core(disabled: {'mine'}))).keys, isNot(contains('mine')));
      save({
        'disabled': ['mine'],
      });
      expect(await loadedCommands(h), isNot(contains('mine')));
      expect((await h.cli(['list'])).$2, matches(RegExp(r'^mine +off', multiLine: true)));
    });

    test('a broken one gives a warning, and den starts', () async {
      write('$own/broken/extension.json', '{');
      put('$own/half', 'half');
      write('$own/half/init.lua', 'den.command(');
      put('$own/skills', 'skills');
      final core = await h.core();
      expect(
        core.log.warnings,
        unorderedEquals([contains('"broken" is not loaded: it cannot be read'), contains('"half" is not loaded')]),
      );
      expect((await commands(core)).keys, contains('skills'), reason: 'it replaces the bundled one of its name');
    });

    test('a checkout that den left behind does not load, but a clone of the user does', () async {
      final source = commit(h, 'one');
      await h.cli(['install', source, '--yes']);
      expect(await loadedCommands(h), contains('one'));
      // As on a second machine with the same settings, after a remove on the first one.
      save({});
      expect(await loadedCommands(h), isNot(contains('one')));

      runGit(h.root.path, ['clone', '--quiet', '${h.root.path}/repo', '$own/mine']);
      expect(await loadedCommands(h), contains('one'));
    });

    test('of two with the same name, only the first one loads, and /reload works', () async {
      put('$own/a', 'mine');
      put('$own/b@v1', 'mine');
      final core = await h.core();
      expect(core.log.warnings, [contains('"mine" is not loaded: its name is taken by the one of')]);
      expect((await commands(core)).keys, contains('mine'));
      await reload(core);
      expect((await commands(core)).keys, contains('mine'));
    });

    test('--disable takes the name of one that --extension replaces', () async {
      put('$own/mine', 'mine');
      put('${h.root.path}/code/mine', 'mine');
      final core = await h.core(disabled: {'mine'}, extensions: ['${h.root.path}/code/mine']);
      expect((await commands(core)).keys, contains('mine'));
    });

    test('an entry in the settings wins over one of the same name', () async {
      put('$own/other', 'mine');
      write('$own/other/init.lua', 'den.command("ignored", function() end)');
      put('${h.root.path}/code/mine', 'mine');
      save({
        'extensions': ['${h.root.path}/code/mine'],
      });
      expect(await loadedCommands(h), allOf(contains('mine'), isNot(contains('ignored'))));
    });
  });

  group('a source in the settings', () {
    test('install of a whole collection replaces another one, and its own parts', () async {
      final [one, two] = [
        for (final name in ['one', 'two']) collection(h, name, extensions: {'a': '', 'b': ''}),
      ];
      expect((await h.cli(['install', one, '--yes'])).$1, 0);
      final before = settings(h)['extensions'] as List;
      expect((await h.cli(['install', two, 'a', '--yes'])).$1, 0);
      expect(settings(h)['extensions'], ['${before.single}/b', endsWith('two/a')]);
      expect((await h.cli(['install', one, '--yes'])).$1, 0);
      expect(settings(h)['extensions'], before);
      expect((await h.cli(['install', two, '--yes'])).$1, 0);
      expect(settings(h)['extensions'], [endsWith('two')]);
    });

    test('needs only a path, which can start with ~', () async {
      h.vars['HOME'] = h.root.path;
      put('${h.root.path}/code/mine', 'mine', capabilities: ['proc']);
      save({
        'extensions': ['~/code/mine'],
      });
      final core = await h.core();
      expect(core.log.warnings, isEmpty);
      expect((await commands(core)).keys, contains('mine'));
      expect((await h.cli(['update', 'mine'])).$1, 0);
    });

    test('that is relative does not load: a repository could bring its own code', () async {
      put('${h.workDir}/mine', 'mine');
      save({
        'extensions': ['mine'],
      });
      final core = await h.core();
      expect(core.log.warnings, [contains('must be a git source, an absolute path or start with ~/')]);
      expect((await commands(core)).keys, isNot(contains('mine')));
    });

    test('install writes ~ for the home directory', () async {
      h.vars['HOME'] = h.root.path;
      final dir = h.extension('local', '');
      expect((await h.cli(['install', dir, '--yes'])).$1, 0);
      expect(settings(h)['extensions'], ['~/ext/local']);
      expect((await h.core()).log.warnings, isEmpty);
    });
  });
}
