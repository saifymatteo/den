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
}
