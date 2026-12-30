import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

const _systemMirror = r'''
  den.provider({ name = "system", context_window = 1000, stream = function(request, emit)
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
    expect(system, contains("Today's date: ${DateTime.now().toIso8601String().substring(0, 10)}"));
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
}
