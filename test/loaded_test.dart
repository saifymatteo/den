import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' show LogicalKey, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'reload_test.dart' show reload;
import 'support/harness.dart';
import 'tui_test.dart' show ctrl;

/// The [field] of each item, by kind, in the `session` or `loaded` message [message].
Map<Object?, List<Object?>> _kinds(Map<String, Object?> message, [String field = 'name']) => {
  for (final kind in message['loaded'] as List)
    (kind as Map)['kind']: [for (final item in kind['items'] as List) (item as Map)[field]],
};

void main() {
  late Harness h;

  setUp(() => h = Harness.create());

  void skill(String name) => File('${h.workDir}/.agents/skills/$name/SKILL.md')
    ..createSync(recursive: true)
    ..writeAsStringSync('---\nname: $name\ndescription: Does $name.\n---\nDo it.');

  test('the session names the context files, the skills, the MCP servers and the extensions', () async {
    h.file('AGENTS.md', 'Use tabs.');
    Directory('${h.root.path}/.den').createSync();
    File('${h.root.path}/.den/AGENTS.md').writeAsStringSync('Be brief.');
    skill('tdd');
    skill('pr');
    File('${h.dataDir}/mcp.json').writeAsStringSync(
      jsonEncode({
        'mcpServers': {
          'broken': {'command': '${h.root.path}/no-server'},
          'unused': {'command': 'x', 'enabled': false},
        },
      }),
    );
    h.vars['HOME'] = h.root.path;
    final core = await h.core();

    final kinds = _kinds(core.info);
    expect(kinds['context'], ['~${Platform.pathSeparator}.den${Platform.pathSeparator}AGENTS.md', 'AGENTS.md']);
    expect(kinds['skills'], ['pr', 'tdd']);
    expect(kinds['mcp'], ['broken'], reason: 'the start does not wait for a server');
    final from = _kinds(core.info, 'from');
    expect(from['skills']!.toSet().single, endsWith(['.agents', 'skills'].join(Platform.pathSeparator)));
    expect(from['mcp']!.single, endsWith('mcp.json'));
    expect(from['extensions']!.toSet(), {'bundled'});
    expect(kinds['extensions'], allOf(contains('bash'), contains('skills'), isNot(contains('echo'))));
  });

  test('extensions share a kind, a later call replaces only its own names, and wrong ones are errors', () async {
    h.script([
      {'text': 'Hi.'},
    ]);
    final one = h.extension('one', r'''
      den.on("session_start", function()
        den.ui.loaded("snippets", { "a", "b" })
        den.ui.loaded("snippets", { "c\27[2J" })
        den.ui.loaded("gone", { "x" })
        den.ui.loaded("gone", {})
      end)
      den.on("before_turn", function() den.ui.loaded("snippets", { 1 }) end)
    ''');
    final two = h.extension('two', 'den.on("session_start", function() den.ui.loaded("snippets", { "d" }) end)');
    final core = await h.core(extensions: [one, two]);

    expect(_kinds(core.info)['snippets'], ['c [2J', 'd']);
    expect(_kinds(core.info).keys, isNot(contains('gone')));
    final seen = await prompt(core, 'hello');
    expect(seen, contains(containsPair('message', contains('a name must be a string or {name, from}'))));
  });

  test('/reload tells what loaded now', () async {
    skill('tdd');
    final core = await h.core();
    skill('pr');
    File('${h.workDir}/.agents/skills/tdd/SKILL.md').deleteSync();

    final seen = await reload(core);

    expect(_kinds(seen.singleWhere((m) => m['type'] == 'loaded'))['skills'], ['pr']);
  });

  test('the option show_loaded turns it off', () async {
    File('${h.dataDir}/settings.json').writeAsStringSync(
      jsonEncode({
        'options': {
          'den': {'show_loaded': false},
        },
      }),
    );
    final core = await h.core();

    expect(core.info['loaded'], isNull);
    expect((await reload(core)).singleWhere((m) => m['type'] == 'loaded')['loaded'], isNull);
    await testNocterm('off', (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info, version: 'v1.2.3'));
      expect(tester.terminalState, isNot(containsText('den v1.2.3')));
    });
  });

  group('the TUI', () {
    Future<void> pump(NoctermTester tester, Core core) => tester.pumpComponent(
      DenTui(messages: core.messages, send: core.send, info: core.info, version: 'v1.2.3', home: h.root.path),
    );

    /// Runs the command [text] to its end.
    Future<void> run(NoctermTester tester, Core core, String text) async {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.enterText(text);
      await tester.sendEnter();
      await done;
      await tester.pump();
    }

    test('starts with one line for each kind; Ctrl+O and a click show all names and their places', () async {
      for (var i = 10; i < 30; i++) {
        skill('skill-$i');
      }
      final core = await h.core();

      await testNocterm('start', size: const Size(80, 40), (tester) async {
        await pump(tester, core);
        expect(tester.terminalState, containsText('▸ den v1.2.3 (ctrl+o to show all) · / for commands'));
        expect(tester.terminalState, containsText('20: skill-10, skill-11'));
        expect(tester.terminalState, isNot(containsText('skill-29')));

        await tester.sendKeyEvent(ctrl(LogicalKey.keyO));
        expect(tester.terminalState, containsText('▾ den v1.2.3'));
        expect(tester.terminalState, containsText('skills      ~'));
        expect(tester.terminalState, containsText('extensions  bundled'));
        expect(tester.terminalState, containsText('skill-29'));

        final title = tester.terminalState.findText('den v1.2.3').single;
        await tester.tap(title.x, title.y);
        expect(tester.terminalState, isNot(containsText('skill-29')));
      });
    });

    test('/reload removes it after the user turned show_loaded off', () async {
      final core = await h.core();
      await testNocterm('off', size: const Size(80, 40), (tester) async {
        await pump(tester, core);
        expect(tester.terminalState, containsText('den v1.2.3'));
        File('${h.dataDir}/settings.json').writeAsStringSync(
          jsonEncode({
            'options': {
              'den': {'show_loaded': false},
            },
          }),
        );
        await run(tester, core, '/reload');
        expect(tester.terminalState, isNot(containsText('den v1.2.3')));
      });
    });

    test('a long kind leaves room for the names', () async {
      final kind = 'kind' * 20;
      final ext = h.extension('long', 'den.on("session_start", function() den.ui.loaded("$kind", { "seen" }) end)');
      final core = await h.core(extensions: [ext]);
      await testNocterm('long', size: const Size(60, 40), (tester) async {
        await pump(tester, core);
        expect(tester.terminalState, containsText('1: seen'));
      });
    });

    test('shows it once after /new and /reload, and not in a resumed session', () async {
      h.script([
        {'text': 'Hi.'},
      ]);
      final core = await h.core();
      await prompt(core, 'hello');

      await testNocterm('again', size: const Size(80, 40), (tester) async {
        await pump(tester, core);
        await run(tester, core, '/new');
        expect(tester.terminalState.findText('den v1.2.3'), hasLength(1));
        await run(tester, core, '/reload');
        expect(tester.terminalState.findText('den v1.2.3'), hasLength(1));
        expect(tester.terminalState, containsText('Reloaded'));
      });

      final id = core.sessions.single['id']! as String;
      await core.close();
      final resumed = await h.core(resume: id);
      await testNocterm('resumed', size: const Size(80, 40), (tester) async {
        await pump(tester, resumed);
        expect(tester.terminalState, containsText('hello'));
        expect(tester.terminalState, isNot(containsText('den v1.2.3')));
      });
    });
  });
}
