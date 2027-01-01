import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart' show Color, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';
import 'tui_test.dart' show inputLine, pumpTui;

/// The `context` message: its `sent`, and its parts as title to text.
Future<(Object?, Map<String, String>)> _context(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'context');
  core.send({'type': 'context'});
  final m = await reply;
  return (m['sent'], {for (final p in (m['parts'] as List).cast<Map>()) '${p['title']}': '${p['text']}'});
}

void main() {
  test('before the first turn only handlers that change nothing run; after it, the parts are what was sent', () async {
    final h = Harness.create()
      ..file('AGENTS.md', 'Be kind.')
      ..file('a.txt', 'alpha')
      ..script([
        {
          'text': 'Looking.',
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final ext = h.extension('memory', '''
      local runs = 0
      den.on("before_turn", function() runs = runs + 1 return "Memory of run " .. runs end)
    ''');
    final core = await h.core(extensions: [ext]);

    final (sentBefore, before) = await _context(core);
    expect(sentBefore, isFalse);
    expect(before['system · context · AGENTS.md'], contains('Be kind.'));
    expect(before['tools · read (1)'], allOf(startsWith('## read\n'), contains('```json\n{')));
    expect(before.keys, isNot(contains('system · memory')));
    expect(before.keys.where((k) => k.startsWith('prompts')), isEmpty);
    expect(before['message · context'], startsWith("Today's date: "));

    await prompt(core, 'read it');
    final (sentAfter, after) = await _context(core);
    expect(sentAfter, isTrue);
    expect(after['system · memory'], 'Memory of run 1', reason: 'neither look ran the handler');
    expect(after['prompts (1)'], 'read it');
    // The message stands where the model gets it: after the prompt, before the replies.
    final titles = [...after.keys];
    expect(titles.sublist(titles.indexOf('prompts (1)')).take(3), ['prompts (1)', 'message · context', 'replies (2)']);
    expect(after['replies (2)'], 'Looking.\n\n───\n\nDone.');
    expect(after['tool results (1)'], contains('alpha'));

    final fresh = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'new'});
    await fresh;
    expect((await _context(core)).$1, isFalse);
  });

  test('each instruction file is a part with its short path, before the first turn and after it', () async {
    final h = Harness.create()..file('AGENTS.md', 'Nearest rule.');
    final home = '${h.root.path}/home';
    Directory('$home/.agents').createSync(recursive: true);
    File('$home/.agents/AGENTS.md').writeAsStringSync('Global rule.');
    File('${h.root.path}/CLAUDE.md').writeAsStringSync('Parent rule.');
    h.vars.addAll({'HOME': home, 'USERPROFILE': home});
    final core = await h.core();
    final slash = Platform.pathSeparator;

    for (final sent in [false, true]) {
      if (sent) await prompt(core, 'hi');
      final (wasSent, parts) = await _context(core);
      expect(wasSent, sent);
      final ofContext = parts.keys.where((title) => title.startsWith('system · context')).toList();
      expect(ofContext, [
        'system · context · environment',
        'system · context · ~$slash.agents${slash}AGENTS.md',
        'system · context · ${h.root.path}${slash}CLAUDE.md',
        'system · context · AGENTS.md',
      ]);
      expect(parts[ofContext[0]], allOf(contains('Working directory: '), isNot(contains('rule.'))));
      for (final (i, rule) in ['Global rule.', 'Parent rule.', 'Nearest rule.'].indexed) {
        expect(parts[ofContext[i + 1]], allOf(startsWith('Project instructions ('), endsWith('):\n$rule')));
      }
    }
  });

  test('a part is rendered markdown, then its exact text in colors; the output of a tool is plain', () async {
    final h = Harness.create()
      ..file('AGENTS.md', '# Rules\n\nUse `tabs`.\n\n[link]: hidden')
      ..file('a.txt', '# no heading')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();
    await prompt(core, 'read it');
    final palette = builtInThemes[defaultTheme]!;

    Future<void> show(String filter, void Function(Color? Function(String text) colorOf) check, {int enter = 1}) =>
        testNocterm('colors', size: const Size(100, 60), (tester) async {
          await pumpTui(tester, core);
          final listed = core.messages.firstWhere((m) => m['type'] == 'context');
          await tester.enterText('/context');
          await tester.sendEnter();
          await listed;
          await tester.pump();
          await tester.enterText(filter);
          for (var i = 0; i < enter; i++) {
            await tester.sendEnter();
          }
          expect(tester.terminalState.containsText('hidden'), filter == 'system context agents' && enter == 2);
          check((text) {
            final at = tester.terminalState.findText(text).first;
            return tester.terminalState.getCellAt(at.x, at.y)!.style.color;
          });
        });

    for (final enter in [1, 3]) {
      await show('system context agents', enter: enter, (colorOf) {
        expect(colorOf('Rules'), palette.accent);
        expect(colorOf('Use tabs.'), isNull);
      });
    }
    await show('system context agents', enter: 2, (colorOf) {
      expect(colorOf('# Rules'), palette.accent);
      expect(colorOf('`tabs`'), palette.code);
    });
    await show('tools read', (colorOf) {
      expect(colorOf('"type"'), palette.good);
    });
    await show('tools read', enter: 2, (colorOf) {
      expect(colorOf('## read'), palette.accent);
      expect(colorOf('"type"'), palette.info);
    });
    await show('tool results', (colorOf) => expect(colorOf('# no heading'), isNot(palette.accent)));
  });

  test('/context lists the parts; enter shows one in place of the transcript, page down scrolls, esc closes', () async {
    final h = Harness.create()..file('AGENTS.md', [for (var i = 100; i < 200; i++) 'rule $i'].join('\n'));
    final core = await h.core();
    await testNocterm('context', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'context');
      await tester.enterText('/context');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      expect(tester.terminalState, containsText('› system · den'));

      await tester.enterText('system context agents');
      await tester.sendEnter();
      expect(tester.terminalState, containsText('rule 100'));
      expect(tester.terminalState, isNot(containsText('rule 125')));
      await tester.sendKey(LogicalKey.pageDown);
      await tester.sendKey(LogicalKey.pageDown);
      expect(tester.terminalState, isNot(containsText('rule 100')));

      await tester.sendEscape();
      expect(tester.terminalState, isNot(containsText('rule 1')));
      expect(inputLine(tester), '');
    });
  });

  test('/context cuts the start of a long path, so the tokens of each part still show', () async {
    final h = Harness.create();
    final deep = '${h.root.path}/${'a-long-directory-name/' * 4}nearest';
    Directory('$deep/work').createSync(recursive: true);
    File('$deep/AGENTS.md').writeAsStringSync('Parent rule.');
    final core = await h.core(cwd: '$deep/work');
    await testNocterm('long path', size: const Size(80, 30), (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'context');
      await tester.enterText('/context');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      final rows = tester.terminalState.getText().split('\n');
      for (final part in [
        'system · den',
        'system · context · environment',
        'nearest${Platform.pathSeparator}AGENTS.md',
      ]) {
        expect(rows.singleWhere((row) => row.contains(part)), matches(r'\d+ +\d+%'), reason: part);
      }
    });
  });
}
