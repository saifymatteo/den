import 'dart:io';

import 'package:den/src/core/session_lock.dart';
import 'package:test/test.dart';

import 'resume_command_test.dart' show command;
import 'support/harness.dart';

void main() {
  test('den resumes a session that another den has open, and both count', () async {
    final h = Harness.create();
    final first = await h.core();
    final second = await h.core();
    await command(second, 'resume', first.log.sessionId);
    expect(second.log.sessionId, first.log.sessionId);

    await command(first, 'new', '');
    expect(SessionLock.closed(second.log.file), isNull);
    final log = second.log.file;
    await command(second, 'new', '');
    final lock = SessionLock.closed(log);
    expect(lock, isNotNull);

    final refused = second.messages.firstWhere((m) => m['type'] == 'error');
    await command(second, 'resume', log.uri.pathSegments.last.replaceFirst('.jsonl', ''));
    expect((await refused)['message'], contains('still runs'));
    lock!.release();
  });

  test('a session with a link to its directory has one lock', () {
    final h = Harness.create();
    final dir = Directory('${h.root.path}/real')..createSync();
    Link('${h.root.path}/link').createSync(dir.path);
    final lock = SessionLock.open(File('${dir.path}/a.jsonl'));
    expect(SessionLock.closed(File('${h.root.path}/link/a.jsonl')), isNull);
    lock!.release();
  });
}
