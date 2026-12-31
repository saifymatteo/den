import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Asks the core for the files of its working directory.
Future<Object?> files(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'files');
  core.send({'type': 'files'});
  return (await reply)['files'];
}

/// A setup with [paths] in its working directory.
Harness withFiles(List<String> paths) {
  final h = Harness.create();
  for (final path in paths) {
    File('${h.workDir}/$path').createSync(recursive: true);
  }
  return h;
}

void main() {
  group('the files message', () {
    test('in a repository has the tracked and the new files, without the ignored and the deleted ones', () async {
      final h = withFiles(['lib/a.dart', 'gone.txt', 'build/out.o', '.github/ci.yml', 'é b.txt'])
        ..file('.gitignore', 'build/\n');
      runGit(h.workDir, ['init', '-q']);
      runGit(h.workDir, ['add', '.']);
      File('${h.workDir}/gone.txt').deleteSync();
      h.file('new.txt', '');

      expect(await files(await h.core()), [
        '.github/',
        '.github/ci.yml',
        '.gitignore',
        'lib/',
        'lib/a.dart',
        'new.txt',
        'é b.txt',
      ]);
    });

    test('outside a repository leaves out hidden names and node_modules', () async {
      final h = withFiles(['a/b/c.txt', '.cache/x', 'node_modules/y/z.js', 'top.txt']);

      // Git must not find a repository above the temp directory.
      final core = await h.core(env: {'GIT_CEILING_DIRECTORIES': h.root.path});
      expect(await files(core), ['a/', 'a/b/', 'a/b/c.txt', 'top.txt']);
    });
  });

  group('the popup of @', () {
    /// Types [text] into the input and waits for the files, or for those of [directory].
    Future<void> type(NoctermTester tester, Core core, String text, {String? directory}) async {
      final listed = core.messages.firstWhere((m) => m['type'] == 'files' && m['directory'] == directory);
      await tester.enterText(text);
      await listed;
      await tester.pump();
    }

    Future<void> pumpTui(NoctermTester tester, Core core, {String? home}) =>
        tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info, home: home));

    Future<void> key(NoctermTester tester, LogicalKey key) => tester.sendKeyEvent(KeyboardEvent(logicalKey: key));

    /// The input line, and the marked row of the popup without its spaces.
    (String, String?) screen(NoctermTester tester) {
      // Left of the sidebar.
      final lines = [for (final line in tester.terminalState.getText().split('\n')) line.split('│').first];
      final rule = lines.lastIndexWhere((l) => l.startsWith('─'));
      final marked = lines.skip(rule).where((l) => l.startsWith(' → ')).firstOrNull;
      return (lines[rule - 1].trim(), marked?.substring(3).trim().replaceAll(RegExp(' +'), ' '));
    }

    test('inside a text, Enter completes the path and the next Enter sends it', () async {
      final h = withFiles(['lib/main.dart', 'domain.txt'])
        ..script([
          {'text': 'Done.'},
        ]);
      final core = await h.core();

      await testNocterm('enter', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, 'read @MAIN');
        expect(screen(tester), ('read @MAIN', 'main.dart lib/'), reason: 'a name that starts with it comes first');
        expect(tester.terminalState, containsText('domain.txt'));
        await tester.sendEnter();
        expect(screen(tester), ('read @lib/main.dart', null));

        final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
        await tester.sendEnter();
        await done;
        final sent = h.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
        expect(sent['text'], 'read @lib/main.dart');
      });
    });

    test('Tab on a directory shows what is in it, Enter takes the directory', () async {
      final core = await withFiles(['lib/src/deep.txt', 'lib/z.txt', 'other.txt']).core();

      await testNocterm('directory', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '@li');
        expect(screen(tester), ('@li', 'lib/'));
        await key(tester, LogicalKey.tab);
        expect(screen(tester), ('@lib/', 'src/ lib/'));
        expect(tester.terminalState, isNot(containsText('other.txt')));
        await tester.sendEnter();
        expect(screen(tester), ('@lib/src/', null));
        await tester.enterText('x');
        expect(screen(tester), ('@lib/src/ x', null));
      });
    });

    test('a path with a space gets quotes; Tab before the answer completes too', () async {
      final core = await withFiles(['my notes.txt']).core();

      await testNocterm('quotes', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'files');
        await tester.enterText('@no');
        await key(tester, LogicalKey.tab);
        await listed;
        await tester.pump();
        expect(screen(tester), ('@"my notes.txt"', null));
      });
    });

    test('Tab on a directory with a space goes on inside the quotes', () async {
      final core = await withFiles(['my dir/a b.txt', 'my dir/c.txt']).core();

      await testNocterm('in quotes', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '@"my d');
        await key(tester, LogicalKey.tab);
        expect(screen(tester), ('@"my dir/"', 'c.txt my dir/'));
        await tester.enterText('a b');
        expect(screen(tester), ('@"my dir/a b"', 'a b.txt my dir/'));
        await tester.sendEnter();
        expect(screen(tester), ('@"my dir/a b.txt"', null));
      });
    });

    test('~/ and ../ list one directory at a time, and the prompt gets the full path for ~', () async {
      final h = withFiles(['in.txt']);
      for (final path in ['home/.rc', 'home/docs/x.txt', 'side/s.txt']) {
        File('${h.root.path}/$path').createSync(recursive: true);
      }
      final core = await h.core();
      final home = '${h.root.path}/home'.replaceAll(r'\', '/');

      await testNocterm('outside', size: const Size(200, 30), (tester) async {
        await pumpTui(tester, core, home: '${h.root.path}/home');
        await type(tester, core, '@~/', directory: '$home/');
        expect(screen(tester).$2, '.rc $home/');
        expect(tester.terminalState, isNot(containsText('in.txt')));
        await tester.enterText('do');
        // The answer for the working directory, from the first `@`, can still come.
        final inside = core.messages.firstWhere((m) => m['type'] == 'files' && m['directory'] == '$home/docs/');
        await key(tester, LogicalKey.tab);
        await inside;
        await tester.pump();
        expect(screen(tester), ('@$home/docs/', 'x.txt $home/docs/'));
        await tester.sendEnter();
        expect(screen(tester).$1, '@$home/docs/x.txt');

        await tester.sendKeyEvent(
          KeyboardEvent(logicalKey: LogicalKey.keyU, modifiers: const ModifierKeys(ctrl: true)),
        );
        await type(tester, core, '@../si', directory: '../');
        await tester.sendEnter();
        expect(screen(tester), ('@../side/', null));
      });
    });

    test('it opens behind a bracket or a backtick', () async {
      final core = await withFiles(['a.txt']).core();

      await testNocterm('wrapped', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, 'see (`@a');
        await tester.sendEnter();
        expect(screen(tester), ('see (`@a.txt', null));
      });
    });

    test('the exact name comes first, then the start of a name, each with directories before files', () async {
      final core = await withFiles(['xapp', 'app.txt', 'deep/app', 'apps/z']).core();

      await testNocterm('order', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '@app');
        final rows = tester.terminalState.getText().split('\n').where((l) => RegExp(r'^ [→ ] \S*app').hasMatch(l));
        expect([for (final row in rows) row.substring(3).split(' ').first], ['app', 'apps/', 'app.txt', 'xapp']);
      });
    });

    test('an @ inside a word opens nothing, and Esc closes the popup', () async {
      final core = await withFiles(['a.txt']).core();

      await testNocterm('none', (tester) async {
        await pumpTui(tester, core);
        await type(tester, core, '@a');
        expect(screen(tester).$2, 'a.txt');
        await key(tester, LogicalKey.escape);
        expect(screen(tester), ('@a', null));
        await tester.enterText(' me@a');
        expect(screen(tester), ('@a me@a', null));
      });
    });
  });
}
