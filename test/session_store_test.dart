import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/core/session_lock.dart';
import 'package:test/test.dart';

import 'resume_command_test.dart' show command;
import 'support/harness.dart';

final _old = DateTime.now().subtract(const Duration(days: 40));

/// Writes a session that was used last at [used], and returns its id.
String _session(
  Harness h,
  String id, {
  String? parent,
  String link = 'forked_from',
  DateTime? used,
  bool agent = false,
}) {
  final file = File('${h.dataDir}/sessions/${agent ? 'agents/' : ''}$id.jsonl')..createSync(recursive: true);
  String entry(String type, Map<String, Object?> data) =>
      '${jsonEncode({'id': '$id-$type', 'parent': null, 'type': type, 'ts': '2026-11-01T00:00:00Z', 'data': data})}\n';
  file
    ..writeAsStringSync(
      entry('session_start', {'cwd': h.workDir, link: ?parent}) + entry('user', {'text': 'prompt of $id'}),
    )
    ..setLastModifiedSync(used ?? _old);
  return id;
}

/// The files below [dir], with `/`, without the locks.
List<String> _files(Harness h, String dir) {
  final root = Directory('${h.dataDir}/$dir');
  if (!root.existsSync()) return [];
  return [
    for (final file in root.listSync(recursive: true))
      if (file is! Directory && file.path.endsWith('.jsonl'))
        file.path.substring(root.path.length + 1).replaceAll(r'\', '/'),
  ]..sort();
}

/// Starts a core with the command /run, which runs Lua with `den.sessions` as `s` and returns JSON.
Future<Core> _core(Harness h) => h.core(
  extensions: [
    h.extension(
      'store',
      '''
      den.command("run", function(code)
        local value = assert(load("local s = ...; " .. code, "run", "t", { pairs = pairs, den = den }))(den.sessions)
        return den.json.encode({ value = value == nil and den.json.null or value })
      end, { argument = { name = "code", description = "Lua" } })
    ''',
      capabilities: ['sessions'],
    ),
  ],
);

/// The value of [code]. Throws the message of an error.
Future<Object?> _run(Core core, String code) async {
  final messages = <Map<String, Object?>>[];
  final listening = core.messages.listen(messages.add);
  await command(core, 'run', code);
  await listening.cancel();
  final errors = messages.where((m) => m['type'] == 'error');
  if (errors.isNotEmpty) throw StateError('${errors.first['message']}');
  final text = messages.lastWhere((m) => m['type'] == 'command_end')['text'] as String;
  return (jsonDecode(text) as Map)['value'];
}

final _since = DateTime.now().subtract(const Duration(days: 30)).millisecondsSinceEpoch;

Future<Map<Object?, Object?>> _trash(Core core, String id, {int? since}) async =>
    await _run(core, 'return s.trash({ "$id" }, ${since ?? _since})') as Map;

Future<String> _trashed(Core core) async =>
    ((await _run(core, 'return s.trashed()') as List).single as Map)['id'] as String;

void main() {
  test('a group has an original, its forks, its subagents and the sessions opened under it', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    _session(h, '2026-b', parent: '2026-a');
    _session(h, '2026-c', parent: '2026-b', link: 'subagent_of', agent: true);
    _session(h, '2026-d', parent: '2026-c', link: 'opened_from', used: DateTime.now());
    _session(h, '2026-e', parent: 'gone');
    final core = await _core(h);

    final groups = (await _run(core, 'return s.groups()') as List).cast<Map<String, Object?>>();

    String ids(Map<String, Object?> group) => [for (final s in group['sessions'] as List) (s as Map)['id']].join(' ');
    expect(
      {for (final group in groups) group['id']: (ids(group), group['open'])},
      {
        core.log.sessionId: (core.log.sessionId, true),
        '2026-a': ('2026-a 2026-b 2026-c 2026-d', false),
        '2026-e': ('2026-e', false),
      },
    );
    final sessions = groups.firstWhere((g) => g['id'] == '2026-a')['sessions'] as List;
    expect(sessions[2], containsPair('kind', 'subagent'));
    expect(sessions[0], allOf(containsPair('label', 'prompt of 2026-a'), containsPair('cwd', h.workDir)));
    expect((await _trash(core, '2026-a'))['kept'], {'2026-a': 'it was used'}, reason: 'one of its sessions was');
  });

  test('a group goes to the trash and back as a whole, and then counts as used', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    _session(h, '2026-b', parent: '2026-a', link: 'subagent_of', agent: true);
    final core = await _core(h);
    final own = '${core.log.sessionId}.jsonl';
    final before = File('${h.dataDir}/sessions/2026-a.jsonl').readAsStringSync();

    expect(await _trash(core, '2026-a'), {
      'done': ['2026-a'],
      'kept': isEmpty,
    });

    expect(_files(h, 'sessions'), [own]);
    final id = await _trashed(core);
    expect(_files(h, 'trash'), ['$id/2026-a.jsonl', '$id/agents/2026-b.jsonl']);
    expect(await _run(core, 'return s.trashed()[1].sessions[1].id'), '2026-a', reason: 'the original comes first');
    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', '2026-a', '-p', 'x']);
    expect(code, 1);
    expect(err, contains('no session "2026-a"'));

    await _run(core, 's.restore("$id")');
    expect(_files(h, 'sessions'), containsAll(['2026-a.jsonl', 'agents/2026-b.jsonl']));
    expect(Directory('${h.dataDir}/trash').listSync(), isEmpty);
    expect(File('${h.dataDir}/sessions/2026-a.jsonl').readAsStringSync(), before);
    expect((await _trash(core, '2026-a'))['kept'], {'2026-a': 'it was used'});
  });

  test('a session that a den has open keeps its group, also when a program without the lock has it', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    _session(h, '2026-b', parent: '2026-a');
    final core = await _core(h);
    final other = await h.core(resume: '2026-b');
    final since = DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch;
    expect((await _trash(core, '2026-a', since: since))['kept'], {'2026-a': 'it is open'});
    await other.close();

    // As a den of an older version.
    final open = File('${h.dataDir}/sessions/2026-b.jsonl').openSync(mode: FileMode.append);
    expect((await _trash(core, '2026-a', since: since))['kept'], contains('2026-a'));
    expect(_files(h, 'sessions'), containsAll(['2026-a.jsonl', '2026-b.jsonl']));
    open.closeSync();
    expect((await _trash(core, '2026-a', since: since))['done'], ['2026-a']);
  });

  test('a restore never overwrites, and then moves nothing', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    _session(h, '2026-b', parent: '2026-a');
    final core = await _core(h);
    await _trash(core, '2026-a');
    final id = await _trashed(core);
    final taken = File('${h.dataDir}/sessions/2026-b.jsonl')..writeAsStringSync('other');

    await expectLater(_run(core, 's.restore("$id")'), throwsA(predicate((e) => '$e'.contains('exists already'))));

    expect(taken.readAsStringSync(), 'other');
    expect(_files(h, 'trash'), ['$id/2026-a.jsonl', '$id/2026-b.jsonl']);
  });

  test('a delete takes only what is old in the trash', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    final core = await _core(h);
    await _trash(core, '2026-a');
    final id = await _trashed(core);

    final kept = await _run(core, 'return s.delete({ "$id", "../sessions" }, $_since)') as Map;
    expect(kept['kept'], {id: 'it came or changed meanwhile', '../sessions': 'there is no such group'});
    expect(_files(h, 'trash'), hasLength(1));

    final later = DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch;
    expect(await _run(core, 'return s.delete({ "$id" }, $later)'), {
      'done': [id],
      'kept': isEmpty,
    });
    expect(Directory('${h.dataDir}/trash').listSync(), isEmpty);
  });

  test('the next call takes back what a crash left between two moves, without overwriting', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    _session(h, '2026-b', parent: '2026-a');
    final trash = Directory('${h.dataDir}/trash');
    final half = Directory('${trash.path}/5-2026-a.moving/agents')..createSync(recursive: true);
    File('${h.dataDir}/sessions/2026-a.jsonl').renameSync('${half.parent.path}/2026-a.jsonl');
    _session(h, '2026-x', agent: true);
    File('${half.path}/2026-x.jsonl').writeAsStringSync('the one in the trash');
    final gone = Directory('${trash.path}/5-2026-z.deleting')..createSync();
    File('${gone.path}/2026-z.jsonl').writeAsStringSync('');
    final core = await _core(h);

    final left = await _trashed(core);

    expect(_files(h, 'sessions'), containsAll(['2026-a.jsonl', '2026-b.jsonl', 'agents/2026-x.jsonl']));
    expect(left, endsWith('-2026-a'));
    expect(left, isNot('5-2026-a'), reason: 'it has all its days again');
    expect(_files(h, 'trash'), ['$left/agents/2026-x.jsonl']);
    expect(File('${trash.path}/$left/agents/2026-x.jsonl').readAsStringSync(), 'the one in the trash');
  });

  test('only one den cleans up at a time', () async {
    final h = Harness.create();
    final core = await _core(h);
    final lock = SessionLock.take(File('${h.dataDir}/sessions/cleanup'));
    await expectLater(_run(core, 'return s.groups()'), throwsA(predicate((e) => '$e'.contains('another cleanup'))));
    lock!.release();
    expect(await _run(core, 'return s.groups()'), hasLength(1));
  });

  test('nothing moves where den cannot lock', () async {
    final h = Harness.create();
    _session(h, '2026-a');
    File('${h.dataDir}/sessions/locks').writeAsStringSync('no directory');
    final core = await _core(h);
    await expectLater(_trash(core, '2026-a'), throwsA(predicate((e) => '$e'.contains('cannot tell which sessions'))));
    expect(_files(h, 'sessions'), contains('2026-a.jsonl'));
  });

  test('a link stays with its group, and a loop of parents is one group', () async {
    final h = Harness.create();
    _session(h, '2026-a', parent: '2026-b');
    _session(h, '2026-b', parent: '2026-a');
    final elsewhere = File('${h.root.path}/c.jsonl');
    File('${h.dataDir}/sessions/${_session(h, '2026-c')}.jsonl').renameSync(elsewhere.path);
    Link('${h.dataDir}/sessions/2026-c.jsonl').createSync(elsewhere.path);
    final core = await _core(h);

    final answer = await _run(core, 'return s.trash({ "2026-a", "2026-c" }, $_since)') as Map;

    expect(answer['done'], ['2026-a']);
    expect(answer['kept'], {'2026-c': 'one of its files is a link'});
  });
}
