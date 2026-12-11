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

  group('edit', () {
    test('applies several non-overlapping replacements in one call', () async {
      final h = Harness.create()..file('f.txt', 'one\ntwo\nthree\n');

      final result = await runTool(h, 'edit', {
        'path': 'f.txt',
        'edits': [
          {'oldText': 'three', 'newText': '3'},
          {'oldText': 'one\n', 'newText': '1\n1b\n'},
        ],
      });

      expect(result['is_error'], false);
      expect(File('${h.workDir}/f.txt').readAsStringSync(), '1\n1b\ntwo\n3\n');
    });

    for (final (name, edits, message) in [
      (
        'an oldText is missing',
        [
          {'oldText': 'b', 'newText': 'B'},
          {'oldText': 'zzz', 'newText': 'Z'},
        ],
        'edit: edit 2: oldText not found in f.txt',
      ),
      (
        'an oldText is not unique',
        [
          {'oldText': 'a', 'newText': 'A'},
        ],
        'edit: edit 1: oldText matches 2 times in f.txt; add context to make it unique',
      ),
      (
        'two edits overlap',
        [
          {'oldText': 'a\nb', 'newText': 'x'},
          {'oldText': 'b\nc', 'newText': 'y'},
        ],
        'edit: edits 1 and 2 overlap',
      ),
    ]) {
      test('returns an error and leaves the file unchanged when $name', () async {
        final h = Harness.create()..file('f.txt', 'a\nb\nc\na\n');

        final result = await runTool(h, 'edit', {'path': 'f.txt', 'edits': edits});

        expect(result['is_error'], true);
        expect(result['content'], message);
        expect(File('${h.workDir}/f.txt').readAsStringSync(), 'a\nb\nc\na\n');
      });
    }

    test('keeps CRLF line endings', () async {
      final h = Harness.create()..file('win.txt', 'one\r\ntwo\r\nthree\r\n');

      final result = await runTool(h, 'edit', {
        'path': 'win.txt',
        'edits': [
          {'oldText': 'one\ntwo', 'newText': 'uno\ndos'},
        ],
      });

      expect(result['is_error'], false);
      expect(File('${h.workDir}/win.txt').readAsStringSync(), 'uno\r\ndos\r\nthree\r\n');
    });
  });
}
