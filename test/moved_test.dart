import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/moved.dart';
import 'package:den/src/release_notes.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'settings_test.dart' show set;
import 'support/harness.dart';

void main() {
  late Harness h;
  late File settings;
  setUp(() {
    h = Harness.create();
    settings = File('${h.dataDir}/settings.json');
  });

  /// Leaves what a den before the move left: a session, and [saved] in the settings. [release]: one without
  /// release notes, as v0.3.0.
  void usedBefore({Map<String, Object?>? saved, bool release = false}) {
    Directory('${h.dataDir}/sessions').createSync();
    File('${h.dataDir}/sessions/old.jsonl').writeAsStringSync('');
    if (!release) File('${h.dataDir}/changelog.json').writeAsStringSync('{"den": "0.3.0"}');
    if (saved != null) settings.writeAsStringSync(jsonEncode(saved));
  }

  List<String> moved({Set<String> disabled = const {}, List<String> extraDirs = const []}) =>
      findMoved(h.dataDir, disabled: disabled, extraDirs: extraDirs);

  /// Runs one prompt with `den -p` and returns stderr.
  Future<String> headless([List<String> args = const []]) async {
    h.script([
      {'text': 'Hi.'},
    ]);
    final (code, out, err) = await h.cli([...args, '--provider', 'echo', '-p', 'hi']);
    expect((code, out), (0, 'Hi.\n'));
    return err;
  }

  test('a new user gets no notice, also after den -p made the first session', () async {
    expect(await headless(), isEmpty);
    expect(await headless(), isEmpty);
    expect(moved(), isEmpty);
  });

  test('names what was on by default or by choice, and not what was off', () {
    usedBefore(
      saved: {
        'disabled': ['meter'],
        'enabled': ['web', 'den-look'],
      },
    );
    expect(moved(), ['agent-messages', 'changes', 'redact', 'web']);
    expect(moved(), ['agent-messages', 'changes', 'redact', 'web'], reason: 'the notice stays until the user acts');
  });

  test('a user of v0.3.0 had only redact on by default', () {
    usedBefore(release: true);
    expect(moved(), ['redact']);
  });

  test('a flag that decides on one keeps it out of the notice for that run', () {
    usedBefore(release: true);
    expect(moved(disabled: {'redact'}), isEmpty);
    expect(moved(extraDirs: [h.extension('redact', '')]), isEmpty);
    expect(moved(), ['redact']);
  });

  test('one that is installed goes from the notice, and does not come back when it is removed', () async {
    final web = h.extension('web', '');
    usedBefore(
      saved: {
        'enabled': ['web'],
        'extensions': {
          'web': {'source': web, 'capabilities': <String>[]},
        },
      },
      release: true,
    );
    expect(moved(), ['redact']);
    await h.cli(['install', h.extension('redact', ''), '--yes']);
    expect(moved(), isEmpty);

    await h.cli(['remove', 'web']);
    await h.cli(['remove', 'redact']);
    expect(moved(), isEmpty);
  });

  test('/extensions turns one off for good, and a reload that fails keeps the notice', () async {
    usedBefore(release: true);
    expect(moved(), ['redact']);
    final core = await h.core();
    expect(core.log.warnings, isEmpty, reason: 'the notice says it already');
    final listed = core.messages.firstWhere((m) => m['type'] == 'extensions');
    core.send({'type': 'extensions'});
    final redact = ((await listed)['extensions'] as List).cast<Map>().singleWhere((e) => e['name'] == 'redact');
    expect(redact, allOf(containsPair('enabled', true), containsPair('problem', contains('den install '))));

    expect((await set(core, {'redact': false, 'echo': false})).$2.single, contains('provider "echo" is gone'));
    expect(moved(), ['redact']);
    expect((await set(core, {'redact': false})).$2, isEmpty);
    expect(moved(), isEmpty);
    expect(await headless(), isEmpty);
  });

  test('options and secrets stay, and work after the install', () async {
    const options = {
      'web': {'service': 'exa'},
    };
    usedBefore(
      saved: {
        'enabled': ['web'],
        'options': options,
      },
      release: true,
    );
    File('${h.dataDir}/auth.json').writeAsStringSync('{"web": {"key": "k-1"}}');
    moved();
    final dir = h.extension(
      'web',
      'den.command("both", function() return den.setting("service") .. den.setting("key") end)',
    );
    File('$dir/extension.json').writeAsStringSync(
      jsonEncode({
        'name': 'web',
        'settings': {
          'service': {'type': 'text', 'default': ''},
          'key': {'type': 'secret'},
        },
      }),
    );
    await h.cli(['install', dir, '--yes']);
    expect((await h.cli(['--provider', 'echo', '-p', '/both'])).$2, 'exak-1\n');
  });

  test('settings that den cannot write give the notice at each start', () {
    usedBefore(release: true);
    // A directory in the place of the new file: also root cannot write it.
    Directory('${settings.path}.new-$pid').createSync();
    expect(moved(), ['redact']);
    expect(moved(), ['redact']);
    expect(settings.existsSync(), isFalse);
  });

  test('den -p says it in one line on stderr, until the user installs it', () async {
    usedBefore(release: true);
    final line = await headless();
    expect(line.trimRight().split('\n'), hasLength(1));
    expect(line, startsWith('den: den no longer has redact built in.'));
    expect(line, contains('install git:github.com/saifymatteo/den-extensions redact'));
    expect(line, contains('masks no secrets'));
    expect(await headless(), line);
    expect(await headless(['--disable', 'redact']), isEmpty);

    await h.cli(['install', h.extension('redact', ''), '--yes']);
    expect(await headless(), isEmpty);
  });

  test('the command names a data dir that is not the default', () {
    final data = Directory(h.dataDir).absolute.path;
    expect(movedNews(['web'], dataDir: h.dataDir).text, contains('den --data-dir "$data" install git:'));
  });

  test('the TUI shows the command at its start', () async {
    final notes = ReleaseNotes.none()..news.add(movedNews(['redact', 'web']));
    final core = await h.core();
    await testNocterm('moved', size: const Size(100, 40), (tester) async {
      await tester.pumpComponent(
        DenTui(messages: core.messages, send: core.send, info: core.info, releaseNotes: notes),
      );
      expect(tester.terminalState, containsText('den no longer has redact, web built in'));
      expect(tester.terminalState, containsText('den install git:github.com/saifymatteo/den-extensions redact web'));
      expect(tester.terminalState, containsText('masks no secrets'));
      expect(tester.terminalState, containsText('/extensions'));
    });
  });
}
