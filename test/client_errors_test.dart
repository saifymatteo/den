import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// Sends [message] and returns the text of the next error.
Future<Object?> _errorOf(Core core, Map<String, Object?> message) async {
  final error = core.messages.firstWhere((m) => m['type'] == 'error');
  core.send(message);
  return (await error.timeout(const Duration(seconds: 5)))['message'];
}

void main() {
  test('after a command without a name, a prompt gets its answer and the core closes', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Still here.'},
      ]);
    final core = await h.core();

    await _errorOf(core, {'type': 'command'});

    final seen = await prompt(core, 'hello').timeout(const Duration(seconds: 5));
    expect(seen.last, {'type': 'turn_end', 'text': 'Still here.'});
    await core.close().timeout(const Duration(seconds: 5));
  });

  test('queued work that cannot write the log reports it, and the work after it runs', () async {
    final h = Harness.create()..script([]);
    // Not `h.core`: its close at the end of the test would fail on the closed log.
    final core = await Core.start(CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'echo', env: h.env));
    core.log.close(); // Each write to the log fails from here on.

    expect(await _errorOf(core, {'type': 'level', 'level': 'high'}), contains('File closed'));

    // The turn needs the log too, so it fails; but it ran, and the client learns that it ended.
    final seen = await prompt(core, 'hello').timeout(const Duration(seconds: 5));
    expect(seen.map((m) => m['type']), containsAllInOrder(['error', 'turn_end']));
    final closed = core.close().then<void>((_) {}, onError: (Object e) => expect(e, isA<FileSystemException>()));
    await closed.timeout(const Duration(seconds: 5));
  });
}
