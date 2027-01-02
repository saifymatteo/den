import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

Future<void> prompt(Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': text});
  await done;
}

Future<void> command(Core core, String name, String args) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': args});
  await done;
}

/// Asks the core for the sessions of its working directory.
Future<List<Map<String, Object?>>> sessions(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'sessions');
  core.send({'type': 'sessions'});
  return [for (final s in (await reply)['sessions'] as List) (s as Map).cast<String, Object?>()];
}

/// Starts a core in [cwd], runs [prompts] and an optional `/name`, closes it.
/// Returns the session id.
Future<String> oldSession(Harness h, List<String> prompts, {String? cwd, String? name}) async {
  final core = await h.core(cwd: cwd);
  for (final p in prompts) {
    await prompt(core, p);
  }
  if (name != null) await command(core, 'name', name);
  // Session file names start with the start time in milliseconds.
  await Future<void>.delayed(const Duration(milliseconds: 5));
  return core.log.sessionId;
}

void main() {
  test('sessions lists the sessions of the cwd only, newest first, labelled by name or first prompt', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final first = await oldSession(h, ['fix the footer\nwith details', 'more']);
    final named = await oldSession(h, ['a prompt'], name: 'named work');
    final other = Directory('${h.root.path}/other')..createSync();
    await oldSession(h, ['elsewhere'], cwd: other.path);
    await oldSession(h, []); // no prompt, no name: nothing to resume
    final core = await h.core();

    final list = await sessions(core);

    expect(list.map((s) => s['id']), [named, first]);
    expect(list.map((s) => s['label']), ['named work', 'fix the footer\nwith details']);
    expect(DateTime.tryParse(list.first['ts'] as String), isNotNull);
  });

  test('/resume <id> replays the old session, restores its level, and the next prompt appends to its log', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'thinking': 'Let me look.',
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
        {'text': 'Again.'},
      ]);
    final old = await h.core();
    old.send({'type': 'level', 'level': 'high'});
    await prompt(old, 'read a.txt');
    final oldId = old.log.sessionId;
    final oldLog = old.log.file;
    await old.close();
    final core = await h.core();
    expect(core.info['level'], 'medium');

    final session = core.messages.firstWhere((m) => m['type'] == 'session');
    await command(core, 'resume', oldId);
    final info = await session;

    expect(info['id'], oldId);
    expect(info['level'], 'high');
    final shown = [
      for (final e in info['transcript'] as List)
        if (!const {'session_start', 'model'}.contains((e as Map)['type'])) e,
    ];
    expect(shown.map((e) => e['type']), ['user', 'assistant', 'tool_call', 'tool_result', 'assistant']);
    expect(shown[1]['data'], containsPair('thinking', 'Let me look.'));
    expect(core.log.file.path, oldLog.path);

    await prompt(core, 'next');
    final types = [for (final e in oldLog.readAsLinesSync().map((l) => l.split('"type":"')[1].split('"').first)) e];
    expect(types.sublist(types.length - 3), ['session_start', 'user', 'assistant']);
  });

  test('/resume with an unknown id keeps the current session', () async {
    final core = await Harness.create().core();
    final id = core.log.sessionId;
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    await command(core, 'resume', 'nope');

    expect((await error)['message'], contains('no session "nope"'));
    expect(core.log.sessionId, id);
  });
}
