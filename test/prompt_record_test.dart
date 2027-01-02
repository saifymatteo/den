import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// `/tell <text>` sends a prompt with a record that starts no turn, and `/ask <text>` one that does. `/records` shows
/// the records of the session.
const _teller = '''
  local records, reloaded = {}, false
  local function tell(text, starts_turn)
    den.prompt(text, { record = { told = text }, starts_turn = starts_turn })
  end
  local text = { argument = { name = "text", description = "What to tell" } }
  den.command("tell", function(given) tell(given, false) end, text)
  den.command("ask", function(given) tell(given) end, text)
  den.command("records", function() return den.json.encode({ list = records, reloaded = reloaded }) end)
  den.on("session_start", function(event) records, reloaded = event.records, event.reloaded end)
  den.on("branch", function(event) records = event.records end)
  den.tool({ name = "slow", run = function() den.ui.status("slow", "runs") den.sleep(300) return "slept" end })
''';

const _slowCall = {
  'text': '',
  'tool_calls': [
    {'name': 'slow', 'input': <String, Object?>{}},
  ],
};

Future<Map<String, Object?>> _next(Core core, String type) =>
    core.messages.firstWhere((m) => m['type'] == type).timeout(const Duration(seconds: 10));

Future<Map<String, Object?>> _run(Core core, String command, [String args = '']) {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == command);
  core.send({'type': 'command', 'name': command, 'args': args});
  return end.timeout(const Duration(seconds: 10));
}

/// What the extension got at the last `session_start` or `branch`: `{list, reloaded}`.
Future<Map<String, Object?>> _started(Core core) async =>
    (jsonDecode('${(await _run(core, 'records'))['text']}') as Map).cast();

/// Sends the prompt [text] as the user and returns the last text of its turn.
Future<Object?> _prompt(Core core, String text) async {
  final end = _next(core, 'turn_end');
  core.send({'type': 'prompt', 'text': text});
  return (await end)['text'];
}

List<Object?> _prompts(Core core) => [
  for (final entry in core.log.path)
    if (entry['type'] == 'user') (entry['data'] as Map)['text'],
];

void main() {
  late Harness h;
  setUp(() => h = Harness.create(context: false));

  Future<Core> start() => h.core(
    extensions: [
      h.extension('teller', _teller, capabilities: ['prompt']),
    ],
  );

  test('a prompt that starts no turn waits for the next one, and comes right after its prompt', () async {
    h.script([
      {'text': 'Hello.'},
    ]);
    final core = await start();
    await _run(core, 'tell', 'by the way');
    await pumpEventQueue();
    expect(_prompts(core), isEmpty);
    expect(await _prompt(core, 'hi'), 'Hello.');
    expect(_prompts(core), ['hi', 'by the way']);
  });

  test('a record is in the line of its prompt: it comes back, and no client gets it', () async {
    h.script([
      {'text': 'Red.'},
    ]);
    final core = await start();
    final (prompt, end) = (_next(core, 'prompt'), _next(core, 'turn_end'));
    await _run(core, 'ask', 'red?');
    expect(await prompt, {'type': 'prompt', 'text': 'red?', 'from': 'teller', 'steered': false});
    await end;
    final line = core.log.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
    expect(line['record'], {
      'extension': 'teller',
      'data': {'told': 'red?'},
    });
    final session = _next(core, 'session');
    core.send({'type': 'session'});
    expect(jsonEncode((await session)['transcript']), isNot(contains('told')));

    await _run(core, 'reload');
    expect(await _started(core), {
      'list': [
        {'told': 'red?'},
      ],
      'reloaded': true,
    });
  });

  test('a prompt with a record that no turn took is gone when the records are given out', () async {
    h.script([
      {'text': 'One.'},
      {'text': 'Two.'},
      {'text': 'Three.'},
    ]);
    final core = await start();
    await _run(core, 'tell', 'lost');
    await _run(core, 'reload');
    expect((await _started(core))['list'], isEmpty);
    await _prompt(core, 'a');
    final first = core.log.entries.lastWhere((e) => e['type'] == 'assistant')['id'];
    await _prompt(core, 'b');

    await _run(core, 'tell', 'of the other branch');
    final moved = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == 'tree');
    core.send({'type': 'tree', 'go': first});
    await moved;
    await _prompt(core, 'c');
    expect(_prompts(core), ['a', 'c']);
  });

  test('a prompt with a record joins the running turn also when a command waits', () async {
    h.script([
      _slowCall,
      {'text': 'Done.'},
    ]);
    final core = await h.core(
      extensions: [
        h.extension(
          'teller',
          '''
          $_teller
          den.on("tool_call", function() den.task(function()
            den.sleep(100)
            den.prompt("in time", { record = { told = 1 } })
          end) end)
        ''',
          capabilities: ['prompt'],
        ),
      ],
    );
    final (slow, end) = (_next(core, 'status'), _next(core, 'turn_end'));
    core.send({'type': 'prompt', 'text': 'go'});
    await slow;
    final named = _run(core, 'name', 'later');
    expect((await end)['text'], 'Done.');
    await named;
    expect(_prompts(core), ['go', 'in time']);
  });

  test('a tool result takes a record: it is in the log line, and neither the model nor a client gets it', () async {
    h.script([
      {
        'text': '',
        'tool_calls': [
          {'id': 'c1', 'name': 'mark', 'input': <String, Object?>{}},
        ],
      },
      {'text': 'Done.'},
    ]);
    final ext = h.extension('marker', '''
      den.tool({ name = "mark", run = function() return { content = "marked", record = { mark = 1 } } end })
      den.on("tool_result", function(event) return { content = event.content .. " " .. tostring(event.record) } end)
      den.on("session_start", function(event)
        if event.reloaded then den.ui.status("records", den.json.encode({ list = event.records })) end
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    final (result, end) = (_next(core, 'tool_result'), _next(core, 'turn_end'));
    core.send({'type': 'prompt', 'text': 'go'});
    expect(await result, {'type': 'tool_result', 'id': 'c1', 'content': 'marked nil', 'is_error': false});
    await end;
    expect(jsonEncode(deriveHistory(core.log.entries)), isNot(contains('"mark":1')));

    // The reload first takes the status of before away.
    final status = core.messages.firstWhere((m) => m['type'] == 'status' && m['text'] != null);
    await _run(core, 'reload');
    expect((await status)['text'], '{"list":[{"mark":1}]}');
  });

  test('a record that is no table is an error of the call', () async {
    final ext = h.extension(
      'wrong',
      'den.command("wrong", function() den.prompt("x", { record = "y" }) end)',
      capabilities: ['prompt'],
    );
    final core = await h.core(extensions: [ext]);
    final error = _next(core, 'error');
    await _run(core, 'wrong');
    expect((await error)['message'], endsWith('den.prompt: record must be a table with names'));
  });
}
