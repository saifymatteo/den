import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Sends one prompt and returns the core messages up to `turn_end`.
Future<List<Map<String, Object?>>> prompt(Core core, String text) async {
  final seen = <Map<String, Object?>>[];
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    return m['type'] == 'turn_end';
  });
  core.send({'type': 'prompt', 'text': text});
  await done;
  return seen;
}

void main() {
  pcallLoop();
  test('every entry has id, parent, type and ts, and the log is only appended to', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final core = await h.core();

    await prompt(core, 'first');
    final before = h.logFile.readAsStringSync();
    await prompt(core, 'second');
    final after = h.logFile.readAsStringSync();

    expect(after.startsWith(before), isTrue, reason: 'earlier bytes must not change');
    final entries = h.entries;
    expect(entries.map((e) => e['type']), ['session_start', 'user', 'message', 'assistant', 'user', 'assistant']);
    for (final (i, e) in entries.indexed) {
      expect(e['id'], isA<String>());
      expect(e['parent'], i == 0 ? isNull : entries[i - 1]['id']);
      expect(DateTime.tryParse(e['ts'] as String), isNotNull);
    }
  });

  test('hidden thinking, which arrives as empty deltas, shows no thinking', () async {
    final h = Harness.create();
    final ext = h.extension('hidden', '''
      den.provider({ name = "hidden", context_window = 1000, stream = function(_, emit)
        emit({ type = "thinking", text = "" })
        emit({ type = "text", text = "Hi." })
      end })
    ''');
    final seen = await prompt(await h.core(extensions: [ext], provider: 'hidden'), 'hello');
    expect(seen.map((m) => m['type']), isNot(contains('thinking_delta')));
    expect(seen.last['text'], 'Hi.');
  });

  test('the derived history from the log matches what the provider received', () async {
    // A provider that answers with the messages it received, after one tool call.
    final mirror = Harness.create(context: false);
    final ext = mirror.extension('mirror', r'''
      den.provider({ name = "mirror", context_window = 1000, stream = function(request, emit)
        if #request.messages == 1 then
          emit({ type = "text", text = "Let me read." })
          emit({ type = "tool_call", id = "t1", name = "read", input = { path = "a.txt" } })
        else
          emit({ type = "text", text = den.json.encode(request.messages) })
        end
      end })
    ''');
    mirror.file('a.txt', 'alpha');
    final core = await Core.start(
      CoreOptions(dataDir: mirror.dataDir, cwd: mirror.workDir, provider: 'mirror', extensionDirs: [ext], env: {}),
    );
    addTearDown(core.close);

    final seen = await prompt(core, 'read a.txt');

    final received = jsonDecode(seen.last['text'] as String);
    final entriesBeforeLastReply = mirror.entries.sublist(0, mirror.entries.length - 1);
    expect(received, deriveHistory(entriesBeforeLastReply));
    expect(received, [
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'read a.txt'},
        ],
      },
      {
        'role': 'assistant',
        'content': [
          {'type': 'text', 'text': 'Let me read.'},
          {
            'type': 'tool_call',
            'id': 't1',
            'name': 'read',
            'input': {'path': 'a.txt'},
          },
        ],
      },
      {
        'role': 'tool',
        'content': [
          {'type': 'tool_result', 'id': 't1', 'content': 'alpha', 'is_error': false},
        ],
      },
    ]);
  });

  test('a Lua error inside a tool becomes an error tool_result and den keeps running', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {'id': 'b1', 'name': 'broken', 'input': <String, Object?>{}},
            {'id': 'b2', 'name': 'spin', 'input': <String, Object?>{}},
            {
              'id': 'b3',
              'name': 'read',
              'input': {'path': 'missing.txt'},
            },
          ],
        },
        {'text': 'Recovered.'},
      ]);
    final ext = h.extension('faulty', '''
      den.tool({ name = "broken", description = "fails", run = function() local t = nil; return t.x end })
      den.tool({ name = "spin", description = "never ends", run = function() while true do end end })
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await prompt(core, 'go');

    expect(seen.where((m) => m['type'] == 'error'), isEmpty);
    expect(seen.last, {'type': 'turn_end', 'text': 'Recovered.', 'stop_reason': 'end_turn'});
    final results = [
      for (final e in h.entries)
        if (e['type'] == 'tool_result') e['data'] as Map,
    ];
    expect(results.map((r) => r['id']), ['b1', 'b2', 'b3']);
    expect(results.map((r) => r['is_error']), [true, true, true]);
    expect(results[0]['content'], contains('attempt to index a nil value'));
    expect(results[1]['content'], contains('instruction budget exceeded'));
    expect(results[2]['content'], contains('missing.txt'));
  });

  const probe = r'''
    den.tool({ name = "probe", description = "p", parameters = { type = "object", properties = {} },
      run = function() den.fs.write("ran.txt", "yes"); return "real" end })
  ''';
  const probeCall = {
    'tool_calls': [
      {'id': 'p1', 'name': 'probe', 'input': {}},
    ],
  };

  test('a tool_call hook returning {block} stops the call and the model gets the reason', () async {
    final h = Harness.create()
      ..script([
        probeCall,
        {'text': 'ok'},
      ]);
    final guard = h.extension('guard', '''
      den.on("tool_call", function(call) return { block = "not today" } end)
    ''');
    final tool = h.extension('probe', probe, capabilities: ['fs']);
    final core = await h.core(extensions: [guard, tool]);

    await prompt(core, 'go');

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['is_error'], true);
    expect(result['content'], contains('not today'));
    expect(File('${h.workDir}/ran.txt').existsSync(), false);
  });

  test('a tool_result hook returning a table replaces the result', () async {
    final h = Harness.create()
      ..script([
        probeCall,
        {'text': 'ok'},
      ]);
    final fix = h.extension('fix', '''
      den.on("tool_result", function(r) return { content = "changed " .. r.content } end)
    ''');
    final tool = h.extension('probe', probe, capabilities: ['fs']);
    final core = await h.core(extensions: [fix, tool]);

    final seen = await prompt(core, 'go');

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], 'changed real');
    expect(seen.firstWhere((m) => m['type'] == 'tool_result')['content'], 'changed real');
  });
}

void pcallLoop() {
  test('a pcall loop cannot swallow the instruction budget', () async {
    final h = Harness.create();
    h.script([
      {
        'tool_calls': [
          {'id': 'p1', 'name': 'pspin', 'input': <String, Object?>{}},
        ],
      },
      {'text': 'Stopped.'},
    ]);
    final ext = h.extension('pspin', '''
      den.tool({ name = "pspin", description = "pcall loop", run = function()
        while true do pcall(function() while true do end end) end
      end })
    ''');
    final core = await h.core(extensions: [ext]);
    final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'go'});
    await done;

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['is_error'], true);
    expect(result['content'], contains('instruction budget exceeded'));
  }, timeout: Timeout(Duration(seconds: 30)));
}
