import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/release_notes.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';

const changelog = '''
# Changelog

## [Unreleased]

- not out yet

## [1.2.0] - 2026-12-30

- third thing

## 1.1.0

- second thing

## [1.0.0]

- first thing
''';

void main() {
  late Harness h;
  late Directory root;
  late String extension;

  setUp(() {
    h = Harness.create();
    root = Directory('${h.root.path}/install')..createSync();
    extension = h.extension('mine', '');
    File('$extension/CHANGELOG.md').writeAsStringSync(changelog);
  });

  void installDen(String version) {
    File('${root.path}/den-version').writeAsStringSync('$version\n');
  }

  void setVersion(Object version) => File(
    '$extension/extension.json',
  ).writeAsStringSync(jsonEncode({'name': 'mine', 'version': version, 'capabilities': <String>[]}));

  ReleaseNotes start({Set<String> disabled = const {}}) =>
      ReleaseNotes.open(h.dataDir, root, extraDirs: [extension], disabled: disabled, changelog: changelog);

  test('the changelog of den has its releases once each, the newest first', () {
    final versions = [for (final r in parseChangelog(File('CHANGELOG.md').readAsStringSync())) r.version];
    expect(versions, contains((0, 3, 0)));
    for (var i = 1; i < versions.length; i++) {
      expect(isNewer(versions[i - 1], versions[i]), isTrue, reason: '${versions[i - 1]} before ${versions[i]}');
    }
  });

  test('an update of an extension shows once, with only the releases since the last start', () {
    setVersion('1.0.0');
    expect(start().news, isEmpty, reason: 'the first start only remembers the version');

    setVersion('1.1.0');
    final (:title, :text) = start().news.single;
    expect(title, 'Updated mine to 1.1.0');
    expect(text, allOf(contains('second thing'), isNot(contains('first thing')), isNot(contains('third thing'))));
    expect(start().news, isEmpty);

    setVersion('1.0.0');
    expect(start().news, isEmpty);
    setVersion('1.1.0');
    expect(start().news, isEmpty, reason: 'an older version in between brings nothing back');
  });

  test('an update of den shows, also for a build between releases', () {
    installDen('v1.0.0');
    expect(start().news, isEmpty);
    installDen('v1.2.0-3-gabc1234');
    final text = start().news.single.text!;
    expect(text.indexOf('second thing'), lessThan(text.indexOf('third thing')), reason: 'the newest is last');
    expect(text, isNot(contains('not out yet')));
  });

  test('a den that is not installed shows all releases of its own changelog, and no news', () {
    final notes = ReleaseNotes.open(h.dataDir, root);
    expect(notes.news, isEmpty);
    expect(notes.of(''), contains('## [0.3.0]'));
    expect(notes.of(''), isNot(contains('Unreleased')));
  });

  test('collapse_changelog gives one line for each', () {
    installDen('v1.0.0');
    setVersion('1.0.0');
    start();
    File('${h.dataDir}/settings.json').writeAsStringSync(
      jsonEncode({
        'options': {
          'den': {'collapse_changelog': true},
        },
      }),
    );
    installDen('v1.1.0');
    setVersion('1.2.0');
    expect(start().news, [
      (title: 'Updated den to 1.1.0. /changelog shows what changed.', text: null),
      (title: 'Updated mine to 1.2.0. /changelog mine shows what changed.', text: null),
    ]);
  });

  test('a damaged changelog.json counts as a first start, and no escape sequence passes', () {
    File('${h.dataDir}/changelog.json').writeAsStringSync('{');
    setVersion('1.0.0');
    expect(start().news, isEmpty);
    expect(parseChangelog('## 1.0.0\r\n\x1b]0;title\x07- a\r\n').single.text, '## 1.0.0\n]0;title- a');
  });

  test('a wrong version stops neither the extension nor den', () async {
    for (final wrong in [1, '99999999999999999999.0.0', '1.0.99999999999999999999', 'next']) {
      setVersion(wrong);
      expect(start().news, isEmpty, reason: '$wrong');
      expect((await h.core(extensions: [extension])).log.warnings, isEmpty, reason: '$wrong');
    }
    expect(File('${h.dataDir}/changelog.json').existsSync(), isFalse);
  });

  test('the TUI shows the news at its start, and /changelog all releases', () async {
    installDen('v1.0.0');
    setVersion('1.1.0');
    start();
    setVersion('1.2.0');
    final notes = start();
    final core = await h.core(extensions: [extension]);

    await testNocterm('changelog', size: const Size(80, 40), (tester) async {
      Future<void> run(String command) async {
        await tester.enterText(command);
        await tester.sendEnter();
        await tester.pump();
      }

      await tester.pumpComponent(
        DenTui(messages: core.messages, send: core.send, info: core.info, releaseNotes: notes),
      );
      expect(tester.terminalState, containsText('Updated mine to 1.2.0'));
      expect(tester.terminalState, containsText('third thing'));
      expect(tester.terminalState, isNot(containsText('second thing')));

      await run('/changelog mine');
      expect(tester.terminalState, containsText('Changelog of mine'));
      expect(tester.terminalState, containsText('second thing'));
      await run('/changelog');
      expect(tester.terminalState, containsText('Changelog of den'));
      await run('/changelog other');
      expect(tester.terminalState, containsText('no changelog of other; extensions with a changelog: mine'));
    });
  });
}
