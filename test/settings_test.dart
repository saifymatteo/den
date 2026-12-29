import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/core/extensions.dart' show ExtensionSource;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'commands_test.dart' show commands;
import 'support/harness.dart';
import 'tui_test.dart' show pumpTui;

/// Turns extensions on or off; returns the text of `command_end` and the errors.
Future<(Object?, List<Object?>)> set(Core core, Map<String, bool> changes) async {
  final errors = <Object?>[];
  final sub = core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add(m['message']));
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'extensions', 'set': changes});
  final text = (await done)['text'];
  await sub.cancel();
  return (text, errors);
}

/// The row of the extension [name] in the picker says [description].
Matcher matchesDescription(String name, String description) => predicate<TerminalState>(
  (state) => RegExp('\\[x\\] $name +${RegExp.escape(description)}').hasMatch(state.getText()),
  'shows "$name" with "$description"',
);

void main() {
  File file(Harness h) => File('${h.dataDir}/settings.json');
  List<Object?> disabled(Harness h) => (jsonDecode(file(h).readAsStringSync()) as Map)['disabled'] as List;

  test('an extension that is turned off stays off in the next den, until it is turned on', () async {
    final h = Harness.create();
    final core = await h.core();
    expect((await commands(core)).keys, contains('claude-code-status'));

    final (text, errors) = await set(core, {'claude-code': false});
    expect(text, startsWith('Reloaded '));
    expect(errors, isEmpty);
    expect((await commands(core)).keys, isNot(contains('claude-code-status')));

    final next = await h.core();
    expect((await commands(next)).keys, isNot(contains('claude-code-status')));
    expect((await h.cli(['list'])).$2, matches(RegExp(r'^claude-code +off +bundled$', multiLine: true)));
    await set(next, {'claude-code': true});
    expect((await commands(next)).keys, contains('claude-code-status'));
  });

  test('a new user gets the minimal set, and turns the others on', () async {
    final h = Harness.create();
    final states = {
      for (final line in (await h.cli(['list'])).$2.trim().split('\n'))
        line.split(RegExp(' +'))[0]: line.split(RegExp(' +'))[1],
    };
    expect([
      for (final MapEntry(:key, :value) in states.entries)
        if (value == 'off') key,
    ], optionalExtensions);

    file(h).writeAsStringSync('{}');
    final core = await h.core();
    expect(core.registry.tools, isNot(contains('fetch')));
    await set(core, {'web': true});
    expect(core.registry.tools, contains('fetch'));
    expect((jsonDecode(file(h).readAsStringSync()) as Map)['enabled'], ['web']);
    await set(core, {'web': false});
    expect(core.registry.tools, isNot(contains('fetch')));
    expect(disabled(h), isEmpty, reason: 'off is the default, so there is nothing to keep');
  });

  test('every bundled extension says what it does', () {
    final silent = [
      for (final source in ExtensionSource.bundled())
        if ((source.manifest.description ?? '').isEmpty) source.manifest.name,
    ];
    expect(silent, isEmpty);
  });

  test('echo is there only for tests', () async {
    final h = Harness.create();
    final core = await h.core(provider: null, interactive: true, env: {'DEN_ECHO_SCRIPT': ''});
    expect(core.registry.providers, isNot(contains('echo')));

    expect((await h.cli(['list'])).$2, isNot(contains('echo')));
    final listed = core.messages.firstWhere((m) => m['type'] == 'extensions');
    core.send({'type': 'extensions'});
    expect([for (final e in (await listed)['extensions'] as List) (e as Map)['name']], isNot(contains('echo')));
  });

  test('a change that cannot load is not saved', () async {
    final h = Harness.create();
    final core = await h.core();
    final (_, errors) = await set(core, {'echo': false});
    expect(errors.single, contains('provider "echo" is gone'));
    expect(disabled(h), isEmpty);

    // The harness starts den with --disable den-look.
    expect((await set(core, {'den-look': true})).$2.single, contains('--disable decides'));
    expect((await set(core, {'nope': false})).$2.single, contains('no extension "nope"'));
  });

  test('a link to a file that does not exist yet stays a link', () async {
    final h = Harness.create();
    Link(file(h).path).createSync('../dotfiles.json');
    await set(await h.core(), {'web': false});
    expect(FileSystemEntity.isLinkSync(file(h).path), isTrue);
    expect(File('${h.root.path}/dotfiles.json').existsSync(), isTrue);
  }, testOn: '!windows');

  test('an extension cannot take the name of a command of the TUI', () async {
    final h = Harness.create();
    final ext = h.extension('mine', 'den.command("extensions", function() end)');
    final core = await h.core(extensions: [ext]);
    expect(core.info['warnings'], [contains('command "extensions" already exists')]);
  });

  test('a write keeps unknown keys and a linked file', () async {
    final h = Harness.create();
    final real = File('${h.root.path}/dotfiles.json')..writeAsStringSync('{"later": 1}');
    Link(file(h).path).createSync(real.path);
    await set(await h.core(), {'skills': false});
    expect(FileSystemEntity.isLinkSync(file(h).path), isTrue);
    expect(jsonDecode(real.readAsStringSync()), {
      'later': 1,
      'disabled': ['skills'],
      'enabled': <Object?>[],
      'extensions': <String, Object?>{},
    });
  }, testOn: '!windows'); // Links need a special right there.

  test('a settings file that is not valid stops the start and stays as it is', () async {
    final h = Harness.create();
    file(h).writeAsStringSync('{"disabled": "web"}');
    final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);
    expect(code, 1);
    expect(err, contains('settings.json is not valid'));
    expect(file(h).readAsStringSync(), '{"disabled": "web"}');
  });

  test('/extensions turns several off with enter and saves them in one reload on esc', () async {
    final h = Harness.create();
    final core = await h.core();
    var reloads = 0;
    core.messages.where((m) => m['type'] == 'command_end').listen((_) => reloads++);

    await testNocterm('extensions', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'extensions');
      await tester.enterText('/extensions');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      expect(tester.terminalState, matchesDescription('bash', 'Tool: runs shell commands'));

      await tester.sendArrowDown(); // past agent-messages
      await tester.sendArrowDown(); // past agents
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [ ] bash'));
      await tester.sendArrowDown(); // past changes
      await tester.sendArrowDown();
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› [ ] claude-code'));
      expect(file(h).readAsStringSync(), isNot(contains('disabled')), reason: 'nothing is saved before esc');

      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.sendEscape();
      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('Reloaded '));
      expect(disabled(h), ['bash', 'claude-code']);
      expect(reloads, 1);
    });
  });
}
