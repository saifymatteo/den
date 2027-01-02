import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _call = {
  'tool_calls': [
    {'id': 'g1', 'name': 'slow', 'input': <String, Object?>{}},
  ],
};

/// A tool that takes long enough for a client message to arrive.
const _slow = r"""
  den.tool({ name = "slow", description = "waits", parameters = { type = "object" }, run = function()
    den.ui.status("slow", "running")
    den.sleep(200)
    return "slept"
  end })
""";

/// The types of the log entries, without `session_start`.
List<Object?> _types(Harness h) => [for (final e in h.entries.skip(1)) e['type']];

/// Sends [messages] once the `slow` tool runs, and collects the core messages of [turns] turns.
Future<List<Map<String, Object?>>> _during(Core core, List<Map<String, Object?>> messages, {int turns = 1}) async {
  final seen = <Map<String, Object?>>[];
  var ends = 0;
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    if (m['type'] == 'status' && m['id'] == 'slow') messages.forEach(core.send);
    return m['type'] == 'turn_end' && ++ends == turns;
  });
  core.send({'type': 'prompt', 'text': 'start'});
  await done;
  return seen;
}

void main() {
  test('a prompt sent while a tool runs reaches the model in the same turn', () async {
    final h = Harness.create(context: false)
      ..script([
        _call,
        {'text': 'Changed course.'},
      ]);
    final core = await h.core(extensions: [h.extension('slow', _slow)]);

    final seen = await _during(core, [
      {'type': 'prompt', 'text': 'stop that'},
    ]);

    expect(_types(h), ['user', 'assistant', 'tool_call', 'tool_result', 'user', 'assistant']);
    expect(seen.last, {'type': 'turn_end', 'text': 'Changed course.', 'stop_reason': 'end_turn'});
    expect(seen.where((m) => m['type'] == 'prompt'), [
      {'type': 'prompt', 'text': 'start', 'steered': false},
      {'type': 'prompt', 'text': 'stop that', 'steered': true},
    ]);
  });

  test('a prompt sent after a command waits for the command', () async {
    final h = Harness.create(context: false)
      ..script([
        _call,
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final core = await h.core(extensions: [h.extension('slow', _slow)]);

    final seen = await _during(core, turns: 2, [
      {'type': 'command', 'name': 'name', 'args': 'work'},
      {'type': 'prompt', 'text': 'next'},
    ]);

    expect(_types(h), ['user', 'assistant', 'tool_call', 'tool_result', 'assistant', 'name', 'user', 'assistant']);
    expect(
      [
        for (final m in seen)
          if (m['type'] == 'turn_end') m['text'],
      ],
      ['One.', 'Two.'],
    );
  });

  test('a cancel leaves a waiting prompt for the next turn', () async {
    final h = Harness.create()
      ..script([
        _call,
        {'text': 'Now this.'},
      ]);
    final core = await h.core(extensions: [h.extension('slow', _slow)]);

    final seen = await _during(core, turns: 2, [
      {'type': 'prompt', 'text': 'do this instead'},
      {'type': 'cancel'},
    ]);

    expect(seen.last['text'], 'Now this.');
    expect(seen.lastWhere((m) => m['type'] == 'prompt')['steered'], false);
  });

  test('a client takes back the newest prompt that waits, also one behind a command', () async {
    final h = Harness.create(context: false)
      ..script([
        _call,
        {'text': 'One.'},
      ]);
    final core = await h.core(extensions: [h.extension('slow', _slow)]);

    final seen = await _during(core, [
      {'type': 'prompt', 'text': 'keep'},
      {'type': 'prompt', 'text': 'typo'},
      {'type': 'command', 'name': 'name', 'args': 'work'},
      {'type': 'prompt', 'text': 'behind'},
      {'type': 'take_back'},
      {'type': 'take_back'},
    ]);
    await core.close();

    expect(
      [
        for (final m in seen)
          if (m['type'] == 'taken_back') m['text'],
      ],
      ['behind', 'typo'],
    );
    final prompts = [
      for (final e in h.entries)
        if (e['type'] == 'user') (e['data'] as Map)['text'],
    ];
    expect(prompts, ['start', 'keep']);
  });

  const ask = r"""
    den.command("ask", function(args) den.prompt("Long text about " .. args, { label = "/ask " .. args }) end,
      { argument = { name = "topic", description = "What to ask about" } })
  """;

  test('an extension command can start a turn, headless too', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Answer.'},
      ]);

    final (code, out, err) = await h.cli([
      '--provider', 'echo', '-e', h.extension('ask', ask, capabilities: ['prompt']), '-p', '/ask dart', //
    ]);

    expect((code, out, err), (0, 'Answer.\n', ''));
    expect(h.entries.singleWhere((e) => e['type'] == 'user')['data'], {
      'text': 'Long text about dart',
      'label': '/ask dart',
      'from': 'ask',
    });
  });

  test('den.prompt needs the prompt capability', () async {
    final h = Harness.create()..script([]);

    final (code, _, err) = await h.cli(['--provider', 'echo', '-e', h.extension('ask', ask), '-p', '/ask dart']);

    expect(code, 1);
    expect(err, contains('prompt needs the "prompt" capability'));
  });

  test('prompts keep their order behind a command', () async {
    final h = Harness.create()
      ..script([
        _call,
        {'text': 'One.'},
        _call,
        {'text': 'Two.'},
        {'text': 'Three.'},
        {'text': 'Four.'},
      ]);
    final core = await h.core(extensions: [h.extension('slow', _slow)]);
    // C arrives while B1 runs its tool; B2 is older, so C must not join B1.
    var running = 0;
    var ends = 0;
    final done = core.messages.firstWhere((m) {
      if (m['type'] == 'status' && m['id'] == 'slow') {
        running++;
        if (running == 1) {
          core
            ..send({'type': 'command', 'name': 'name', 'args': 'work'})
            ..send({'type': 'prompt', 'text': 'B1'})
            ..send({'type': 'prompt', 'text': 'B2'});
        } else {
          core.send({'type': 'prompt', 'text': 'C'});
        }
      }
      return m['type'] == 'turn_end' && ++ends == 4;
    });
    core.send({'type': 'prompt', 'text': 'A'});
    await done;

    final prompts = [
      for (final e in h.entries)
        if (e['type'] == 'user') (e['data'] as Map)['text'],
    ];
    expect(prompts, ['A', 'B1', 'B2', 'C']);
  });

  test('den.prompt sends nothing when another session than the one it is for is open', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final dir = h.extension(
      'reporter',
      """
      den.command("report", function(session)
        den.prompt("late report", { session = session })
      end, { argument = { name = "session", description = "The id of a session" } })
    """,
      capabilities: ['prompt'],
    );
    final core = await h.core(extensions: [dir]);
    final old = core.log.sessionId;
    final renewed = core.messages.firstWhere((m) => m['type'] == 'session');
    core.send({'type': 'command', 'name': 'new', 'args': ''});
    await renewed;

    Future<Map<String, Object?>> report(String session) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'report', 'args': session});
      return end;
    }

    expect((await report(old))['prompted'], isNot(true));
    final turn = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    expect((await report(core.log.sessionId))['prompted'], isTrue);
    await turn;
    expect(core.log.entries.where((e) => e['type'] == 'user'), hasLength(1));
  });
}
