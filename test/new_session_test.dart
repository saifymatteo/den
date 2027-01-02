import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Sends `/new` and returns the core messages up to its `command_end`.
Future<List<Map<String, Object?>>> newSession(Core core) async {
  final seen = <Map<String, Object?>>[];
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    return m['type'] == 'command_end';
  });
  core.send({'type': 'command', 'name': 'new', 'args': ''});
  await done;
  return seen;
}

Future<void> prompt(Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': text});
  await done;
}

List<String> types(File log) => [for (final line in log.readAsLinesSync()) (jsonDecode(line) as Map)['type'] as String];

void main() {
  test('/new opens a second log; the next prompt goes there and the old log stays unchanged', () async {
    final h = Harness.create(context: false)
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final core = await h.core();
    await prompt(core, 'first');
    final old = core.log.file;
    final oldBytes = old.readAsStringSync();

    final seen = await newSession(core);
    await prompt(core, 'second');

    final session = seen.singleWhere((m) => m['type'] == 'session');
    expect(session['id'], isNot(old.uri.pathSegments.last.replaceAll('.jsonl', '')));
    final logs = Directory(
      '${h.dataDir}/sessions',
    ).listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl')).toList();
    expect(logs, hasLength(2));
    final fresh = File(session['log'] as String);
    expect(types(fresh), ['session_start', 'user', 'assistant']);
    expect(old.readAsStringSync(), oldBytes);
  });

  test('/new runs the session_start hooks for the new session', () async {
    final h = Harness.create();
    final ext = h.extension('starts', r'''
      den.on("session_start", function(event) den.ui.status("started", event.session_id) end)
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await newSession(core);

    final session = seen.singleWhere((m) => m['type'] == 'session');
    expect(seen, contains(containsPair('text', session['id'])));
    expect((session['status'] as Map)['started'], session['id']);
  });
}
