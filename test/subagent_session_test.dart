import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

/// The logs of the subagents in the data dir of [h].
List<File> _logs(Harness h) => [
  for (final file in Directory('${h.dataDir}/sessions/agents').listSync().whereType<File>())
    if (file.path.endsWith('.jsonl')) file,
];

String _idOf(File log) => log.uri.pathSegments.last.replaceFirst('.jsonl', '');

List<Map<String, Object?>> _entries(File log) => [
  for (final line in log.readAsLinesSync()) jsonDecode(line) as Map<String, Object?>,
];

void main() {
  test('--parent records the session that started it, apart from the sessions of the user', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Found it.'},
      ]);

    final (code, out, err) = await h.cli(['--provider', 'echo', '--parent', 'p1', '-p', 'look']);

    expect((code, out), (0, 'Found it.\n'), reason: err);
    final log = _logs(h).single;
    expect(_entries(log).first, containsPair('data', containsPair('subagent_of', 'p1')));
    expect(Directory('${h.dataDir}/sessions').listSync().whereType<File>(), isEmpty);
    final (continued, _, why) = await h.cli(['--provider', 'echo', '--continue', '-p', 'x']);
    expect(continued, 1);
    expect(why, contains('no session to continue'));
    final (chosen, _, unknown) = await h.cli(['-p', 'x']);
    expect(chosen, 1, reason: 'the last model is not that of a subagent');
    expect(unknown, contains('no provider selected'));
  });

  test('--parent is only for a new headless run', () async {
    final h = Harness.create();
    for (final args in [
      ['--parent', 'p1'],
      ['--parent', 'p1', '-p', 'x', '--continue'],
      ['--parent', 'p1', '-p', 'x', '--resume', 'old'],
    ]) {
      final (code, _, err) = await h.cli(args);
      expect(code, 64, reason: '$args');
      expect(err, contains('--parent'));
    }
  });

  test('--resume with the id of a subagent goes on in its log, with all tools', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {'text': 'Found it.'},
        {
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Read it.'},
      ]);
    await h.cli(['--provider', 'echo', '--parent', 'p1', '--tools', 'bash', '-p', 'look']);
    final log = _logs(h).single;

    final (code, out, err) = await h.cli(['--resume', _idOf(log), '-p', 'read it']);

    expect((code, out), (0, 'Read it.\n'), reason: err);
    final result = _entries(log).singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], contains('alpha'));
    expect(_logs(h), hasLength(1));
  });
}
