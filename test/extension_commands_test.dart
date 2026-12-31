import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart' show runCli;
import 'package:den/src/core/sources.dart';
import 'package:test/test.dart';

import 'commands_test.dart' show commands;
import 'support/harness.dart';

/// Commits an extension `mine` with the command /[command] to the repository
/// `repo`, and tags it [tag]. Returns the git source.
String commit(Harness h, String command, {List<String> capabilities = const [], String? tag, String name = 'mine'}) {
  final dir = Directory('${h.root.path}/repo');
  void git(List<String> args) => runGit(dir.path, args);

  if (!dir.existsSync()) {
    dir.createSync();
    git(['init', '--quiet']);
  }
  File('${dir.path}/extension.json').writeAsStringSync(jsonEncode({'name': name, 'capabilities': capabilities}));
  File('${dir.path}/init.lua').writeAsStringSync('den.command("$command", function() end)');
  git(['add', '-A']);
  git(['commit', '--quiet', '-m', command]);
  if (tag != null) git(['tag', tag]);
  return Uri.file(dir.path).toString();
}

/// The only checkout of an installed extension.
String checkout(Harness h) => Directory('${h.dataDir}/extensions').listSync().single.path;

Map<String, Object?> settings(Harness h) =>
    jsonDecode(File('${h.dataDir}/settings.json').readAsStringSync()) as Map<String, Object?>;

Future<Iterable<Object?>> loadedCommands(Harness h) async => (await commands(await h.core())).keys;

/// Updates [name] while its new files go away during the question, so they cannot move to their place.
Future<int> updateWithoutFiles(Harness h, String name) => runCli(
  ['--data-dir', h.dataDir, 'update', name],
  env: h.env,
  out: StringBuffer(),
  err: StringBuffer(),
  confirm: (_) {
    final checkouts = Directory('${h.dataDir}/extensions').listSync().whereType<Directory>();
    checkouts.singleWhere((dir) => dir.path.contains('.new-')).deleteSync(recursive: true);
    return true;
  },
);

void main() {
  test('install asks, and installs a git extension only after a yes', () async {
    final h = Harness.create();
    final source = commit(h, 'one', capabilities: ['proc']);

    final (noCode, question, _) = await h.cli(['install', source], answer: false);
    expect(noCode, 1);
    expect(question, contains('run any command (proc)'));
    final (nobodyCode, _, nobody) = await h.cli(['install', source]);
    expect(nobodyCode, 1);
    expect(nobody, contains('--yes'));
    expect(File('${h.dataDir}/settings.json').existsSync(), isFalse);
    expect(Directory('${h.dataDir}/extensions').listSync(), isEmpty, reason: 'no checkout stays behind');

    expect((await h.cli(['install', source], answer: true)).$1, 0);
    expect(await loadedCommands(h), contains('one'));
    expect((await h.cli(['list'])).$2, matches(RegExp('^mine +on +${RegExp.escape(source)}\$', multiLine: true)));

    expect((await h.cli(['remove', 'mine'])).$1, 0);
    expect(await loadedCommands(h), isNot(contains('one')));
    expect(Directory('${h.dataDir}/extensions').listSync(), isEmpty);
  });

  test('update takes new commits, but asks before it gives more access', () async {
    final h = Harness.create();
    final source = commit(h, 'one');
    await h.cli(['install', source, '--yes']);
    expect((await h.cli(['update', '--extensions'])).$2, contains('mine: up to date'));

    commit(h, 'two');
    expect((await h.cli(['update', 'mine'])).$2, contains('mine: updated'));
    expect(await loadedCommands(h), contains('two'));

    commit(h, 'three', capabilities: ['http']);
    final (code, out, err) = await h.cli(['update', '--extensions']);
    expect(code, 1);
    expect(err, contains('--yes'));
    expect(out, contains('use the network (http)'));
    expect(await loadedCommands(h), contains('two'));

    expect((await h.cli(['update', '--extensions', '--yes'])).$1, 0);
    expect(await loadedCommands(h), contains('three'));
    // It has that access already, so the next update asks nothing. The settings do not repeat it.
    commit(h, 'four', capabilities: ['http']);
    expect((await h.cli(['update', 'mine'])).$1, 0);
    expect(settings(h)['extensions'], [source]);
  });

  test('a tag pins the version', () async {
    final h = Harness.create();
    final source = commit(h, 'one', tag: 'v1');
    commit(h, 'two');
    await h.cli(['install', '$source@v1', '--yes']);
    expect((await h.cli(['update', 'mine'])).$2, contains('up to date'));
    expect(await loadedCommands(h), contains('one'));
  });

  // Without its files, an extension has the name of the repository.
  test('update fetches files that are missing, as on a machine that shares the settings', () async {
    final h = Harness.create();
    await h.cli(['install', commit(h, 'one'), '--yes']);
    Directory('${h.dataDir}/extensions').deleteSync(recursive: true);

    final core = await h.core();
    expect(core.log.warnings, [contains('run den update repo')]);
    expect((await h.cli(['update', '--extensions'])).$1, 0);
    expect(await loadedCommands(h), contains('one'));
  });

  test('on another machine, update asks once for the access of an extension in the shared settings', () async {
    final h = Harness.create();
    await h.cli([
      'install',
      commit(h, 'one', capabilities: ['http']),
      '--yes',
    ]);
    Directory('${h.dataDir}/extensions').deleteSync(recursive: true);

    final (code, out, _) = await h.cli(['update', 'repo'], answer: false);
    expect(code, 1);
    expect(out, allOf(contains('mine is new on this machine'), contains('(http)')));
    expect((await h.cli(['update', 'repo'], answer: true)).$1, 0);
    expect((await h.cli(['update', 'mine'])).$1, 0);
    expect(await loadedCommands(h), contains('one'));
  });

  test('update repairs damaged files, and keeps the old ones when it cannot save the settings', () async {
    final h = Harness.create();
    final source = commit(h, 'one');
    await h.cli(['install', source, '--yes']);
    File('${checkout(h)}/init.lua').deleteSync();
    await h.cli(['update', '--extensions']);
    expect(await loadedCommands(h), contains('one'));

    commit(h, 'two');
    // A directory in the place of the temporary file makes the write fail, for root too.
    final block = Directory('${h.dataDir}/settings.json.new-$pid')..createSync();
    expect((await h.cli(['install', source, '--yes'])).$1, 1);
    block.deleteSync();
    expect(await loadedCommands(h), contains('one'));
  });

  test('an update that fails halfway brings the old files and the old approval back', () async {
    final h = Harness.create();
    await h.cli(['install', commit(h, 'one'), '--yes']);
    final before = settings(h);
    commit(h, 'two', capabilities: ['http']);
    expect(await updateWithoutFiles(h, 'mine'), 1);
    expect(settings(h), before);
    expect(await loadedCommands(h), contains('one'));
    expect([for (final e in Directory('${h.dataDir}/extensions').listSync()) e.uri.pathSegments], hasLength(1));
  });

  test('a change of the settings during the question of install is kept', () async {
    final h = Harness.create();
    final dir = h.extension('local', '');
    final code = await runCli(
      ['--data-dir', h.dataDir, 'install', dir],
      env: h.env,
      out: StringBuffer(),
      err: StringBuffer(),
      confirm: (_) {
        File('${h.dataDir}/settings.json').writeAsStringSync('{"disabled": ["web"]}');
        return true;
      },
    );
    expect(code, 0);
    expect(settings(h)['disabled'], ['web']);
    expect(settings(h)['extensions'], [endsWith('local')]);
  });

  test('one extension that fails does not stop the others', () async {
    final h = Harness.create();
    final local = h.extension('local', '');
    await h.cli(['install', local, '--yes']);
    await h.cli(['install', commit(h, 'one'), '--yes']);
    Directory(local).deleteSync(recursive: true);
    commit(h, 'two');

    final (code, out, err) = await h.cli(['update', '--extensions']);
    expect(code, 1);
    expect(err, contains('local: no directory'));
    expect(out, contains('mine: updated'));
  });

  test('a directory loads in place, also when it wants more access later', () async {
    final h = Harness.create();
    final dir = h.extension('local', 'den.command("here", function() end)');
    expect((await h.cli(['install', dir, '--yes'])).$1, 0);
    expect(await loadedCommands(h), contains('here'));

    h.extension('local', 'den.command("here", function() end)', capabilities: ['proc']);
    expect(await loadedCommands(h), contains('here'));
    expect((await h.cli(['update', 'local'])).$1, 0);
    await h.cli(['remove', 'local']);
    expect(File('$dir/init.lua').existsSync(), isTrue, reason: 'remove leaves the directory of the user alone');
  });

  test('install warns when it replaces a bundled extension', () async {
    final h = Harness.create();
    final dir = h.extension('skills', '');
    expect((await h.cli(['install', dir], answer: false)).$2, contains('replaces the bundled "skills"'));
  });

  test('install refuses a bad name, an unknown capability and a missing extension', () async {
    final h = Harness.create();
    Future<String> refused(String source) async {
      final (code, _, err) = await h.cli(['install', source, '--yes']);
      expect(code, 1);
      return err;
    }

    final bad = h.extension('bad', '');
    File('$bad/extension.json').writeAsStringSync('{"name": "../../escape"}');
    expect(await refused(bad), contains('bad extension name'));
    File('$bad/extension.json').writeAsStringSync('{"name": "bad", "capabilities": ["root"]}');
    expect(await refused(bad), contains('unknown capabilities ["root"]'));
    expect(await refused(h.workDir), contains('no extension there'));
    expect(await refused('${h.root.path}/nowhere'), contains('no directory'));
    expect(await refused(Uri.file('${h.root.path}/nowhere').toString()), contains('git failed'));

    await h.cli(['install', commit(h, 'one'), '--yes']);
    expect(await refused(checkout(h)), contains('belongs to den'));
    final sibling = Directory('${h.dataDir}/extensions-src')..createSync();
    File('$bad/init.lua').copySync('${sibling.path}/init.lua');
    File('${sibling.path}/extension.json').writeAsStringSync('{"name": "sibling"}');
    expect((await h.cli(['install', sibling.path, '--yes'])).$1, 0);
    expect(await loadedCommands(h), contains('one'));
  });

  test('a broken installed extension gives a warning, and den starts without it', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    await h.cli(['install', h.extension('mine', 'den.command('), '--yes']);
    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);
    expect((code, out), (0, 'Hi.\n'));
    expect(err, contains('warning: extension "mine" is not loaded: mine:1:'));
    expect(await h.cli(['--provider', 'echo', '--disable', 'mine', '-p', 'hi']), (0, 'Hi.\n', ''));
  });

  test('an extension that fails half-way leaves nothing behind', () async {
    final h = Harness.create();
    String source(String end) =>
        '''
      den.tool({ name = "half_tool", run = function() end })
      den.provider({ name = "half", context_window = 1000, stream = function() end })
      den.command("half", function() end, { description = "Half", inline = true })
      den.key("ctrl+alt+h", function() end)
      den.on("session_start", function() den.ui.status("half", "on") end)
      den.on("before_turn", function() return "half" end, { preview = true })
      $end
    ''';
    final ext = h.extension('half', source('error("no more")'));

    final core = await h.core(extensions: [ext]);

    expect(core.info['warnings'], [contains('extension "half" is not loaded: half:7: no more')]);
    expect(core.info['status'], isNot(contains('half')));
    final registry = core.registry;
    expect(registry.tools, isNot(contains('half_tool')));
    expect(registry.providers, isNot(contains('half')));
    expect(registry.commands, isNot(contains('half')));
    expect(registry.inlineCommands, isNot(contains('half')));
    expect(registry.commandDescriptions, isNot(contains('half')));
    expect(registry.keyInfo.map((k) => k['key']), isNot(contains('ctrl+alt+h')));

    // Once it is repaired, /reload takes it: no name is in use.
    h.extension('half', source(''));
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'reload', 'args': ''});
    expect((await done)['text'], startsWith('Reloaded'));
    expect(core.registry.tools, contains('half_tool'));
  });

  test('a missing provider names the extension that did not load', () async {
    final h = Harness.create();
    final (code, _, err) = await h.cli(['--provider', 'mine', '-e', h.extension('mine', 'den.provider('), '-p', 'hi']);
    expect(code, 1);
    expect(err, allOf(contains('unknown provider "mine"'), contains('extension "mine" is not loaded')));
  });

  test('update den and update of extensions stay apart', () async {
    final h = Harness.create();
    await h.cli(['install', commit(h, 'one'), '--yes']);

    // `dart test` runs no packaged den, so its own update stops before the network.
    final (_, selfOut, selfErr) = await h.cli(['update']);
    expect(selfOut, '');
    expect(selfErr, contains('not a release'));
    final (_, extOut, extErr) = await h.cli(['update', '--extensions']);
    expect(extOut, contains('mine: up to date'));
    expect(extErr, '');
    final (_, allOut, allErr) = await h.cli(['update', '--all']);
    expect(allOut, contains('mine: up to date'));
    expect(allErr, contains('not a release'));

    expect((await h.cli(['update', 'mine', '--all'])).$1, 64);
    expect((await h.cli(['update', 'nope'])).$2, isEmpty);
  });

  test('parseGitSource finds the ref after the path, not the user', () {
    expect(parseGitSource('git:github.com/u/r@v1'), (url: 'https://github.com/u/r', ref: 'v1'));
    expect(parseGitSource('git@github.com:u/r'), (url: 'git@github.com:u/r', ref: null));
    expect(parseGitSource('git@github.com:u/r@feat/x'), (url: 'git@github.com:u/r', ref: 'feat/x'));
    expect(parseGitSource('ssh://git@host/r.git'), (url: 'ssh://git@host/r.git', ref: null));
    expect(parseGitSource('file:///C:/u/r@v1'), (url: 'file:///C:/u/r', ref: 'v1'));
    expect(() => parseGitSource('git:github.com/u/r:web@v1'), throwsStateError, reason: 'the ref goes first');
    expect(() => parseGitSource('https://token@github.com/u/r'), throwsStateError);
    expect(() => parseGitSource('git:github.com/u/r@--upload-pack=x'), throwsStateError);
  });

  test('an item of the settings is a source, and can name one extension of a git collection', () {
    void both(String text, String source, String? directory) {
      final entry = parseInstalled(text);
      expect(entry, (source: source, directory: directory), reason: text);
      expect(installedText(entry), text);
    }

    both('git:github.com/u/r:web', 'git:github.com/u/r', 'web');
    both('git:github.com/u/r@v1:web', 'git:github.com/u/r@v1', 'web');
    both('git@github.com:u/r:web', 'git@github.com:u/r', 'web');
    both('https://host:8080/u/r:web', 'https://host:8080/u/r', 'web');
    // No directory: a host, a port and a drive have a colon too.
    for (final text in [
      'git@github.com:r',
      'git:host:22/r',
      'https://host:8080/r',
      'file:///C:/r',
      r'C:\u\r',
      '~/a:b',
    ]) {
      both(text, text, null);
    }
  });

  test('den reads the extensions of den 0.4, and writes them as a list', () async {
    final h = Harness.create();
    String put(String name) => h.extension(name, 'den.command("$name", function() end)');
    final old = {
      'one': {'source': put('one'), 'capabilities': <String>[]},
      'two': {'source': '${h.root.path}/ext', 'directory': 'two', 'capabilities': <String>[]},
      'web': {'source': 'git:github.com/u/r', 'directory': 'web', 'capabilities': <String>[]},
    };
    put('two');
    File('${h.dataDir}/settings.json').writeAsStringSync(jsonEncode({'extensions': old}));
    expect(await loadedCommands(h), containsAll(['one', 'two']));
    await h.cli(['remove', 'one']);
    expect(settings(h)['extensions'], ['${h.root.path}/ext/two', 'git:github.com/u/r:web']);
  });
}
