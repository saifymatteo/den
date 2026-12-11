import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

/// A provider that answers with the JSON of the messages it received.
const _mirror = r'''
  den.provider({ name = "mirror", context_window = 1000, stream = function(request, emit)
    emit({ type = "text", text = den.json.encode(request.messages) })
  end })
''';

Map<String, Object?> _text(String role, String text) => {
  'role': role,
  'content': [
    {'type': 'text', 'text': text},
  ],
};

void main() {
  test('--continue sends the full derived history and appends to the same log', () async {
    final h = Harness.create();
    final ext = h.extension('mirror', _mirror);
    final args = ['--provider', 'mirror', '-e', ext];

    final (code1, out1, _) = await h.cli([...args, '-p', 'first']);
    expect(code1, 0);
    final firstEntries = h.entries;

    final (code2, out2, err2) = await h.cli([...args, '--continue', '-p', 'second']);

    expect(err2, isEmpty);
    expect(code2, 0);
    final firstAnswer = out1.trim();
    expect(jsonDecode(out2), [_text('user', 'first'), _text('assistant', firstAnswer), _text('user', 'second')]);
    final entries = h.entries; // still one log file
    expect(entries.map((e) => e['type']), ['session_start', 'user', 'assistant', 'session_start', 'user', 'assistant']);
    expect(entries.sublist(0, 3), firstEntries);
    for (final (i, e) in entries.indexed.skip(1)) {
      expect(e['parent'], entries[i - 1]['id']);
    }
  });

  test('--resume skips a truncated last line with a warning and keeps the log readable', () async {
    final h = Harness.create();
    final ext = h.extension('mirror', _mirror);
    final args = ['--provider', 'mirror', '-e', ext];
    await h.cli([...args, '-p', 'first']);
    final sessionId = h.logFile.uri.pathSegments.last.replaceAll('.jsonl', '');
    final complete = h.entries;
    h.logFile.writeAsStringSync('{"id":"dead', mode: FileMode.append); // crash during a write

    final (code, out, err) = await h.cli([...args, '--resume', sessionId, '-p', 'second']);

    expect(code, 0);
    expect(err, contains('warning'));
    expect(err, contains('line 4'));
    expect(jsonDecode(out), hasLength(3));
    final lines = h.logFile.readAsLinesSync();
    expect(lines[3], '{"id":"dead');
    final added = [for (final l in lines.skip(4)) jsonDecode(l) as Map<String, Object?>];
    expect(added.map((e) => e['type']), ['session_start', 'user', 'assistant']);
    expect(added.first['parent'], complete.last['id']);

    // The fragment stays a separate line, so a later resume still works.
    final (code3, out3, err3) = await h.cli([...args, '--resume', sessionId, '-p', 'third']);
    expect(code3, 0);
    expect(err3, contains('line 4'));
    expect(jsonDecode(out3), hasLength(5));
  });

  test('--continue picks the latest session of the working directory', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'a']);
    final other = Directory('${h.root.path}/other')..createSync();
    await h.cli(['--provider', 'echo', '--cwd', other.path, '-p', 'b']);

    final (code, out, _) = await h.cli(['--provider', 'echo', '--continue', '-p', 'c']);

    expect(code, 0);
    expect(out, 'Two.\n');
  });

  test('--resume with an unknown session fails with a clear message', () async {
    final h = Harness.create();
    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', 'nope', '-p', 'x']);
    expect(code, 1);
    expect(err, contains('no session "nope"'));
  });
}
