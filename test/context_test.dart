import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

const _systemMirror = r'''
  den.provider({ name = "system", context_window = 100000, stream = function(request, emit)
    emit({ type = "text", text = request.system })
  end })
''';

Future<String> _system(Harness h) async {
  final core = await h.core(extensions: [h.extension('system', _systemMirror)], provider: 'system');
  final seen = await prompt(core, 'hi');
  return seen.last['text'] as String;
}

void main() {
  void expectBasics(String system, Harness h) {
    expect(system, contains('Working directory: ${h.workDir}'));
    expect(system, contains('Platform: ${Platform.operatingSystem}'));
    expect(system, isNot(contains("Today's date")));
  }

  test('AGENTS.md is added to the system prompt, and wins over CLAUDE.md', () async {
    final h = Harness.create()
      ..file('AGENTS.md', 'Use tabs.')
      ..file('CLAUDE.md', 'Use spaces.');
    final system = await _system(h);
    expectBasics(system, h);
    expect(system, contains('Use tabs.'));
    expect(system, isNot(contains('Use spaces.')));
  });

  test('CLAUDE.md is the fallback', () async {
    final h = Harness.create()..file('CLAUDE.md', 'Use spaces.');
    final system = await _system(h);
    expectBasics(system, h);
    expect(system, contains('Use spaces.'));
  });

  test('without either file only the environment is added', () async {
    final h = Harness.create();
    final system = await _system(h);
    expectBasics(system, h);
    expect(system, isNot(contains('Project instructions')));
  });

  test('the guides of den are named by their path, before the instructions, and only when they are there', () async {
    final h = Harness.create()..file('AGENTS.md', 'Use tabs.');
    expect(await _system(h), isNot(contains('You run in den')));

    final docs = Directory('docs').absolute.path;
    h.vars['DEN_DOCS_DIR'] = docs;
    final system = await _system(h);
    expect(system, contains('$docs${Platform.pathSeparator}README.md'));
    expect(system.indexOf('You run in den'), lessThan(system.indexOf('Use tabs.')));
    for (final name in RegExp(
      r'\b\w+\.md\b',
    ).allMatches(system.split('Project instructions').first.split('You run in den').last)) {
      expect(File('$docs/${name[0]}').existsSync(), isTrue, reason: name[0]);
    }

    h.vars['DEN_DOCS_DIR'] = '${h.root.path}/gone';
    expect(await _system(h), isNot(contains('You run in den')));
  });

  test('the parts give the system prompt the same bytes as one text did', () async {
    final h = Harness.create()..file('AGENTS.md', 'Nearest rule.\n\n');
    final home = '${h.root.path}/home';
    Directory('$home/.agents').createSync(recursive: true);
    File('$home/.agents/AGENTS.md').writeAsStringSync('');
    final docs = Directory('docs').absolute.path;
    h.vars.addAll({'HOME': home, 'USERPROFILE': home, 'DEN_DOCS_DIR': docs});
    final slash = Platform.pathSeparator;

    expect(
      await _system(h),
      'You are an agent working in a project directory. Use the tools to inspect and change it. '
      'Decide the workflow yourself. Be brief.\n'
      '\n'
      'Working directory: ${h.workDir}\n'
      'Platform: ${Platform.operatingSystem}\n'
      '\n'
      'You run in den, an agent harness that its user can change. Before you answer a question about den, or change '
      'what it does (a setting, theme, key, model, skill, MCP server or instruction, or a new tool, /command, widget '
      'or hook), read $docs${slash}README.md. It leads to the guide and the file of the smallest change.\n'
      '\n'
      'Project instructions ($home$slash.agents${slash}AGENTS.md):\n'
      '\n'
      '\n'
      'Project instructions (${h.workDir}${slash}AGENTS.md):\n'
      'Nearest rule.\n\n',
    );
  });

  test('global and parent instructions come before those of the working directory', () async {
    final h = Harness.create()..file('AGENTS.md', 'Nearest rule.');
    Directory('${h.root.path}/home/.agents').createSync(recursive: true);
    File('${h.root.path}/home/.agents/AGENTS.md').writeAsStringSync('Global rule.');
    File('${h.root.path}/AGENTS.md').writeAsStringSync('Parent rule.');
    h.vars['HOME'] = '${h.root.path}/home';

    final system = await _system(h);

    final found = [
      for (final rule in ['Global rule.', 'Parent rule.', 'Nearest rule.']) system.indexOf(rule),
    ];
    expect(found, everyElement(greaterThan(0)));
    expect(found, orderedEquals([...found]..sort()));
  });

  test("den's own global file replaces the shared one, and the files of pi do not count", () async {
    final h = Harness.create();
    for (final (dir, text) in [('.pi/agent', 'From pi.'), ('.agents', 'Shared.'), ('.den', 'From den.')]) {
      Directory('${h.root.path}/home/$dir').createSync(recursive: true);
      File('${h.root.path}/home/$dir/AGENTS.md').writeAsStringSync(text);
    }
    h.vars.addAll({'HOME': '${h.root.path}/home', 'PI_CODING_AGENT_DIR': '${h.root.path}/home/.pi/agent'});

    final system = await _system(h);
    expect(system, contains('From den.'));
    expect(system, isNot(contains('Shared.')));

    Directory('${h.root.path}/home/.den').deleteSync(recursive: true);
    expect(await _system(h), contains('Shared.'));

    Directory('${h.root.path}/home/.agents').deleteSync(recursive: true);
    expect(await _system(h), isNot(contains('From pi.')));
  });

  test('a working directory with . and .. parts reads each file once, from the real parents', () async {
    final h = Harness.create()..file('AGENTS.md', 'Nearest rule.');
    Directory('${h.root.path}/other').createSync();
    File('${h.root.path}/other/AGENTS.md').writeAsStringSync('Rule of another project.');
    final core = await h.core(
      extensions: [h.extension('system', _systemMirror)],
      provider: 'system',
      cwd: '${h.root.path}/other/../work/.',
    );

    final system = (await prompt(core, 'hi')).last['text'] as String;

    expect('Nearest rule.'.allMatches(system), hasLength(1));
    expect(system, isNot(contains('Rule of another project.')));
  });

  group('the date', () {
    Future<void> send(Core core, Map<String, Object?> message) async {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send(message);
      await done;
    }

    test(
      'comes once, also after a reload, a restart and a fork; again when a compaction or /tree took it away',
      () async {
        final h = Harness.create();
        final mirror = h.extension('system', _systemMirror);
        var core = await h.core(extensions: [mirror], provider: 'system');
        int dates() => jsonEncode(deriveHistory(core.log.path)).split("Today's date: ").length - 1;

        final seen = await prompt(core, 'one');
        expect(dates(), 1);
        expect(jsonEncode(seen), isNot(contains("Today's date")), reason: 'the user does not see it');
        await send(core, {'type': 'command', 'name': 'reload'});
        await prompt(core, 'two');
        final id = core.log.sessionId;
        await core.close();
        core = await h.core(extensions: [mirror], provider: 'system', resume: id);
        expect(jsonEncode(core.info), isNot(contains("Today's date")));
        await prompt(core, 'three');
        await send(core, {'type': 'command', 'name': 'fork'});
        await prompt(core, 'four');
        expect(dates(), 1);

        await send(core, {'type': 'command', 'name': 'compact', 'args': ''});
        expect(dates(), 0);
        await prompt(core, 'five');
        await prompt(core, 'six');
        expect(dates(), 1);

        await send(core, {'type': 'tree', 'go': core.log.path.firstWhere((e) => e['type'] == 'user')['id']});
        expect(dates(), 0);
        await prompt(core, 'another way');
        expect(dates(), 1);
      },
    );

    test('a compaction that keeps the turn of the date does not repeat it', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('system', _systemMirror)], provider: 'system');
      await prompt(core, 'one');
      // As if the first turn was on another day: the second one gets the date.
      final first = core.log.entries.firstWhere((e) => e['type'] == 'message');
      (first['data']! as Map)['text'] = "Today's date: 2020-01-01";
      await prompt(core, 'two');
      await send(core, {'type': 'command', 'name': 'compact', 'args': ''});
      await prompt(core, 'three');

      final prompts = deriveHistory(core.log.path).where((m) => m['role'] == 'user').toList();
      expect([for (final m in prompts) (m['content'] as List).length], [1, 2, 1], reason: 'summary, two, three');
    });
  });
}
