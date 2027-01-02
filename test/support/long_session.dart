import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// Gives the model a memory once, and a reminder at the third turn, as `hindsight` does.
const _memory = '''
  den.on("before_turn", function(event)
    if #event.sent == 0 then return { message = "MEMORY of " .. event.prompt } end
    if event.prompt == "three" then return { message = "REMINDER" } end
  end)
''';

/// The date of the first turn of [longSession].
const firstDay = '2020-01-01';

/// The requests of [longSession]: one for each turn, and one for the summary of the `/compact` before the last.
const longSessionRequests = 7;

/// Runs six turns with all that could change the start of a request: a memory, a new day with a resume, a reminder, a
/// `/reload`, a `/fork` and a `/compact`.
Future<void> longSession(Harness h, {required String provider, String? model}) async {
  final memory = h.extension('memory', _memory);
  Future<Core> start([String? resume]) async {
    final core = await Core.start(
      CoreOptions(
        dataDir: h.dataDir,
        cwd: h.workDir,
        provider: provider,
        model: model,
        resume: resume,
        extensionDirs: [memory],
        env: h.env,
      ),
    );
    addTearDown(core.close);
    return core;
  }

  Future<void> send(Core core, Map<String, Object?> message, String end) async {
    final errors = <Object?>[];
    final done = core.messages.firstWhere((m) {
      if (m['type'] == 'error') errors.add(m['message']);
      return m['type'] == end;
    });
    core.send(message);
    await done;
    expect(errors, isEmpty);
  }

  var core = await start();
  await send(core, {'type': 'prompt', 'text': 'one'}, 'turn_end');
  await core.close();
  // The first turn was on another day.
  final log = h.logFile;
  log.writeAsStringSync(log.readAsStringSync().replaceAll(RegExp(r"(?<=Today's date: )[\d-]+"), firstDay));
  core = await start(core.log.sessionId);
  await send(core, {'type': 'prompt', 'text': 'two'}, 'turn_end');
  await send(core, {'type': 'prompt', 'text': 'three'}, 'turn_end');
  await send(core, {'type': 'command', 'name': 'reload'}, 'command_end');
  await send(core, {'type': 'prompt', 'text': 'four'}, 'turn_end');
  await send(core, {'type': 'command', 'name': 'fork'}, 'command_end');
  await send(core, {'type': 'prompt', 'text': 'five'}, 'turn_end');
  await send(core, {'type': 'command', 'name': 'compact'}, 'command_end');
  await send(core, {'type': 'prompt', 'text': 'six'}, 'turn_end');
  await core.close();
}

/// Checks that each of the requests [bodies] of a [longSession] starts with the bytes of the one before it, so the
/// prompt cache of the API holds, and that each message came once, at its turn. After the compaction, only the
/// conversation is new: the system prompt and the tools stay.
void expectStable(List<Map<String, Object?>> bodies) {
  expect(bodies, hasLength(longSessionRequests));
  String bytes(Object? value) => jsonEncode(_unmarked(value)).replaceAll(RegExp(r"(?<=Today's date: )[\d-]+"), 'DAY');
  final system = bytes(bodies.first['system']);
  expect(system, contains('Working directory: '));
  expect(system, isNot(contains("Today's date")));
  expect(bodies.first['tools'], isNotEmpty);
  final beforeCompaction = bodies.sublist(0, 5);
  for (final (i, body) in [...beforeCompaction, bodies.last].indexed) {
    expect(bytes(body['system']), system, reason: 'the system prompt of turn $i');
    expect(bytes(body['tools']), bytes(bodies.first['tools']), reason: 'the tools of turn $i');
  }
  for (final (i, body) in beforeCompaction.indexed.skip(1)) {
    final before = bodies[i - 1]['messages']! as List;
    final now = body['messages']! as List;
    expect(now.length, greaterThan(before.length));
    expect(bytes(now.sublist(0, before.length)), bytes(before), reason: 'the earlier messages of call $i');
  }

  final prompts = [
    for (final m in (beforeCompaction.last['messages']! as List).cast<Map>())
      if (m['role'] == 'user') [for (final block in m['content'] as List) '${(block as Map)['text']}'],
  ];
  final today = DateTime.now().toIso8601String().substring(0, 10);
  expect(prompts, [
    ['one', "Today's date: $firstDay", 'MEMORY of one'],
    ['two', "Today's date: $today"],
    ['three', 'REMINDER'],
    ['four'],
    ['five'],
  ]);
}

/// [value] without cache marks: they move with the end of the conversation, and are no part of what the API caches.
Object? _unmarked(Object? value) => switch (value) {
  Map() => {
    for (final MapEntry(:key, :value) in value.entries)
      if (key != 'cache_control') '$key': _unmarked(value),
  },
  List() => [for (final item in value) _unmarked(item)],
  _ => value,
};
