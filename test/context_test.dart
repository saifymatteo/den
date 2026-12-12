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
}
