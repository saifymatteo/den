import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// A provider that answers with the JSON of the messages it received, or
/// with a fixed summary for a summary request.
const _mirror = r'''
  den.provider({ name = "mirror", context_window = 1000, stream = function(request, emit)
    if request.purpose == "compact" then
      emit({ type = "text", text = "SUMMARY of " .. #request.messages .. " messages" })
    else
      emit({ type = "text", text = den.json.encode(request.messages) })
    end
  end })
''';

void main() {
  group('derived history with compact entries', historyTable);

  test('a Lua compact handler can replace the summary', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final ext = h.extension('short', '''
      den.on("compact", function(c)
        return "short: " .. #c.messages .. " messages, was " .. c.summary
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    await prompt(core, 'one');
    await prompt(core, 'two');

    await _command(core, 'compact');

    final compact = h.entries.last;
    expect(compact['type'], 'compact');
    expect((compact['data'] as Map)['summary'], 'short: 2 messages, was [echo: 1 replies] Summary of 3 messages.');
  });

  test('den.command adds a command; its result ends the command', () async {
    final h = Harness.create();
    final ext = h.extension('hello', '''
      den.command("hello", function(args) return "hello " .. args end, { argument = { name = "who", description = "Whom to greet" } })
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await _command(core, 'hello', 'world');
    final unknown = await _command(core, 'nope');

    expect(seen, [
      {'type': 'command_end', 'name': 'hello', 'text': 'hello world'},
    ]);
    expect(unknown.first, {'type': 'error', 'message': 'unknown command /nope'});
  });

  test('a second /compact does not summarize the summary again', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final core = await h.core();
    await prompt(core, 'one');
    await prompt(core, 'two');
    await _command(core, 'compact');

    final again = await _command(core, 'compact');
    expect(again.singleWhere((m) => m['type'] == 'error')['message'], '/compact: nothing to compact');
    expect(h.entries.where((e) => e['type'] == 'compact'), hasLength(1));
  });

  test('/compact with only the current prompt reports that there is nothing to compact', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
      ]);
    final core = await h.core();
    await prompt(core, 'one');

    final seen = await _command(core, 'compact');

    expect(seen, contains(equals({'type': 'error', 'message': '/compact: nothing to compact'})));
    expect(h.entries.where((e) => e['type'] == 'compact'), isEmpty);
  });

  test('den compacts before a provider call when the meter passes 80 % of the context window', () async {
    final h = Harness.create(context: false)
      ..script([
        {
          'text': 'One.',
          'usage': {'input': 159999},
        },
        {'text': 'Two.'},
      ]);
    Future<(int, String, String)> run(List<String> args) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await runCli(
        ['--data-dir', h.dataDir, '--cwd', h.workDir, '--provider', 'echo', ...args],
        env: h.env,
        out: out,
        err: err,
      );
      return (code, '$out', '$err');
    }

    // 159999 of 200000 tokens: just below 80 % until the next prompt adds to it.
    expect(await run(['-p', 'one']), (0, 'One.\n', ''));
    expect(h.entries.map((e) => e['type']), ['session_start', 'user', 'assistant']);

    expect(await run(['--continue', '-p', 'two']), (0, 'Two.\n', ''));

    final entries = h.entries;
    expect(entries.map((e) => e['type']), [
      'session_start',
      'user',
      'assistant',
      'session_start',
      'user',
      'compact',
      'assistant',
    ]);
    final compact = entries[5]['data'] as Map;
    expect(compact['from'], entries[0]['id']);
    expect(compact['to'], entries[3]['id']);
    // user, assistant and the summary request.
    expect(compact['summary'], '[echo: 1 replies] Summary of 3 messages.');
    expect(deriveHistory(entries), [
      _summary('[echo: 1 replies] Summary of 3 messages.'),
      _text('user', 'two'),
      _text('assistant', 'Two.'),
    ]);
  });

  test('/compact summarizes all but the last turn and keeps every earlier log byte', () async {
    final h = Harness.create(context: false);
    final core = await Core.start(
      CoreOptions(
        dataDir: h.dataDir,
        cwd: h.workDir,
        provider: 'mirror',
        extensionDirs: [h.extension('mirror', _mirror)],
        env: {},
      ),
    );
    addTearDown(core.close);
    await prompt(core, 'one');
    await prompt(core, 'two');
    final before = h.logFile.readAsStringSync();

    final seen = await _command(core, 'compact');

    expect(seen.where((m) => m['type'] == 'error'), isEmpty);
    expect(h.logFile.readAsStringSync().startsWith(before), isTrue, reason: 'earlier bytes must not change');
    final entries = h.entries;
    final compact = entries.last;
    expect(compact['type'], 'compact');
    // The range runs from the root to the reply before the last prompt.
    expect(compact['data'], {'from': entries[0]['id'], 'to': entries[2]['id'], 'summary': 'SUMMARY of 3 messages'});
    final told = seen.singleWhere((m) => m['type'] == 'compact');
    expect(told, containsPair('summary', 'SUMMARY of 3 messages'));
    expect(told, allOf(containsPair('prompts', 1), containsPair('tool_calls', 0)));
    expect(told['after'], seen.lastWhere((m) => m['type'] == 'meter')['used']);

    final reply = await prompt(core, 'three');
    final received = jsonDecode(reply.last['text'] as String) as List;
    expect(received, [
      _summary('SUMMARY of 3 messages'),
      _text('user', 'two'),
      _text('assistant', (entries[4]['data'] as Map)['text'] as String),
      _text('user', 'three'),
    ]);
  });
}

Entry _e(String id, String? parent, String type, Map<String, Object?> data) => {
  'id': id,
  'parent': parent,
  'type': type,
  'data': data,
};

Map<String, Object?> _text(String role, String text) => {
  'role': role,
  'content': [
    {'type': 'text', 'text': text},
  ],
};

Map<String, Object?> _summary(String text) => _text('user', '$summaryPrefix$text');

void historyTable() {
  final turn1 = [
    _e('s', null, EntryType.sessionStart, {}),
    _e('u1', 's', EntryType.user, {'text': 'one'}),
    _e('a1', 'u1', EntryType.assistant, {'text': 'One.'}),
  ];
  final turn2 = [
    _e('u2', 'a1', EntryType.user, {'text': 'two'}),
    _e('a2', 'u2', EntryType.assistant, {'text': 'Two.'}),
  ];
  final compact1 = _e('c1', 'a2', EntryType.compact, {'from': 's', 'to': 'a1', 'summary': 'S1'});
  final turn3 = [
    _e('u3', 'c1', EntryType.user, {'text': 'three'}),
    _e('a3', 'u3', EntryType.assistant, {'text': 'Three.'}),
  ];

  Entry message(String id, String parent, String extension) =>
      _e(id, parent, EntryType.message, {'extension': extension, 'text': 'from $extension'});
  Map<String, Object?> block(String extension) => {'type': 'text', 'text': 'from $extension', 'extension': extension};

  final cases = <String, (List<Entry>, List<Object?>)>{
    'the messages of extensions join the prompt of their turn': (
      [
        turn1[0],
        turn1[1],
        message('m1', 'u1', 'a'),
        message('m2', 'm1', 'b'),
        _e('a1', 'm2', EntryType.assistant, {'text': 'One.'}),
        ...turn2,
      ],
      [
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'one'},
            block('a'),
            block('b'),
          ],
        },
        _text('assistant', 'One.'),
        _text('user', 'two'),
        _text('assistant', 'Two.'),
      ],
    ),
    'the summary takes the place of the range; the kept turns follow': (
      [...turn1, ...turn2, compact1],
      [_summary('S1'), _text('user', 'two'), _text('assistant', 'Two.')],
    ),
    'entries after the compact entry follow the kept turns': (
      [...turn1, ...turn2, compact1, ...turn3],
      [
        _summary('S1'),
        _text('user', 'two'),
        _text('assistant', 'Two.'),
        _text('user', 'three'),
        _text('assistant', 'Three.'),
      ],
    ),
    'a nested compaction replaces the earlier summary and more': (
      [
        ...turn1,
        ...turn2,
        compact1,
        ...turn3,
        _e('c2', 'a3', EntryType.compact, {'from': 'c1', 'to': 'a2', 'summary': 'S2'}),
      ],
      [_summary('S2'), _text('user', 'three'), _text('assistant', 'Three.')],
    ),
    'a compact entry with an unknown range changes nothing': (
      [
        ...turn1,
        _e('c9', 'a1', EntryType.compact, {'from': 'x', 'to': 'a1', 'summary': 'S'}),
      ],
      [_text('user', 'one'), _text('assistant', 'One.')],
    ),
  };
  for (final MapEntry(key: name, value: (entries, messages)) in cases.entries) {
    test(name, () => expect(deriveHistory(entries), messages));
  }
}

Future<List<Map<String, Object?>>> _command(Core core, String name, [String args = '']) async {
  final seen = <Map<String, Object?>>[];
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    return m['type'] == 'command_end';
  });
  core.send({'type': 'command', 'name': name, 'args': args});
  await done;
  return seen;
}
