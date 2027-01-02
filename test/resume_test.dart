import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/core/confine.dart' show comparablePath;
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
  test('a tool call cut by a crash gets an error result, so the session can continue', () {
    Map<String, Object?> entry(int id, String type, Map<String, Object?> data) => {
      'id': '$id',
      'parent': id == 0 ? null : '${id - 1}',
      'type': type,
      'data': data,
    };
    final messages = deriveHistory([
      entry(0, 'user', {'text': 'go'}),
      entry(1, 'assistant', {'text': ''}),
      entry(2, 'tool_call', {'id': 'a', 'name': 'read', 'input': {}}),
      entry(3, 'tool_call', {'id': 'b', 'name': 'bash', 'input': {}}),
      entry(4, 'tool_result', {'id': 'a', 'content': 'ok'}),
      // den crashed here; a later run sent the next prompt.
      entry(5, 'user', {'text': 'go on'}),
      entry(6, 'assistant', {'text': ''}),
      entry(7, 'tool_call', {'id': 'c', 'name': 'bash', 'input': {}}),
    ]);

    expect([for (final m in messages) m['role']], ['user', 'assistant', 'tool', 'user', 'assistant', 'tool']);
    List<Object?> results(int i) => [
      for (final r in (messages[i]['content'] as List).cast<Map>()) [r['id'], r['is_error']],
    ];
    expect(results(2), [
      ['a', false],
      ['b', true],
    ]);
    expect(results(5), [
      ['c', true],
    ]);
  });

  test('--continue sends the full derived history and appends to the same log', () async {
    final h = Harness.create(context: false);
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
    final h = Harness.create(context: false);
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

  test('--continue and /resume know a working directory by any of its paths', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    // As an old den logged it: the path that the user gave.
    File('${h.dataDir}/sessions/old.jsonl')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        [
          for (final (i, (type, data)) in [
            ('session_start', {'cwd': '${h.workDir}/'}),
            ('user', {'text': 'old prompt'}),
          ].indexed)
            '${jsonEncode({'id': 'e$i', 'parent': i == 0 ? null : 'e0', 'type': type, 'ts': '2026-01-01T00:00:0${i}Z', 'data': data})}\n',
        ].join(),
      );
    // This den saw the data dir before, so it says nothing about moved extensions (ADR 0022).
    File('${h.dataDir}/settings.json').writeAsStringSync('{"moved": true}');
    final other = '${h.workDir}/../work/.';

    final (code, _, err) = await h.cli(['--provider', 'echo', '--cwd', other, '--continue', '-p', 'next']);
    expect((code, err), (0, ''));
    expect(h.entries.map((e) => e['type']), contains('assistant'), reason: 'it continued the only session');
    final started = h.entries.firstWhere((e) => (e['data'] as Map)['resumed'] == true)['data'] as Map;
    String key(Object? path) => comparablePath(path as String, windows: Platform.isWindows);
    expect(key(started['cwd']), key(h.workDir));

    final core = await h.core(cwd: other);
    expect(core.sessions.map((s) => s['label']), ['old prompt']);
  });

  test('paths compare without case and with both separators on Windows only', () {
    expect(comparablePath(r'C:\Work\Den\', windows: true), comparablePath('c:/work/den', windows: true));
    expect(comparablePath('/Work', windows: false), isNot(comparablePath('/work', windows: false)));
    expect(comparablePath('/', windows: false), '/');
  });

  test('--continue picks the session used last, not one that was only opened or that started later', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
        {'text': 'Three.'},
      ]);
    final first = await h.core();
    final done = first.messages.firstWhere((m) => m['type'] == 'turn_end');
    first.send({'type': 'prompt', 'text': 'a'});
    await done;
    await first.close();
    await h.cli(['--provider', 'echo', '-p', 'b']);
    await h.cli(['--provider', 'echo', '--resume', first.log.sessionId, '-p', 'c']);
    await (await h.core()).close();

    final (code, out, _) = await h.cli(['--provider', 'echo', '--continue', '-p', 'd']);

    expect((code, out), (0, 'Three.\n'));
  });

  test('--resume with an unknown session fails with a clear message', () async {
    final h = Harness.create();
    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', 'nope', '-p', 'x']);
    expect(code, 1);
    expect(err, contains('no session "nope"'));
  });
}
