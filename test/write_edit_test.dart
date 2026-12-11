import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Runs one tool call through `den -p` with the echo provider and returns the tool_result data.
Future<Map> runTool(Harness h, String name, Map<String, Object?> input) async {
  h.script([
    {
      'tool_calls': [
        {'id': 'c1', 'name': name, 'input': input},
      ],
    },
    {'text': 'Done.'},
  ]);
  final (code, out, _) = await h.cli(['--provider', 'echo', '-p', 'go']);
  expect(code, 0);
  expect(out, 'Done.\n');
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

void main() {
  group('write', () {
    test('creates parent directories', () async {
      final h = Harness.create();

      final result = await runTool(h, 'write', {'path': 'a/b/new.txt', 'content': 'hello\n'});

      expect(result['is_error'], false);
      expect(File('${h.workDir}/a/b/new.txt').readAsStringSync(), 'hello\n');
    });

    test('overwrites an existing file', () async {
      final h = Harness.create()..file('old.txt', 'a much longer old content\n');

      final result = await runTool(h, 'write', {'path': 'old.txt', 'content': 'new\n'});

      expect(result['is_error'], false);
      expect(File('${h.workDir}/old.txt').readAsStringSync(), 'new\n');
    });
  });
}
