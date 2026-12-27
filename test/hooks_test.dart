import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  test('stop fires after a failed turn, with the error', () async {
    // An empty script: the echo provider fails the turn.
    final h = Harness.create()..script([]);
    final ext = h.extension('watch', '''
      den.on("stop", function(event) den.ui.status("stop", event.error and "failed" or "ok") end)
    ''');
    final core = await h.core(extensions: [ext]);
    final status = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'stop');

    final seen = await prompt(core, 'hello');

    expect(seen.where((m) => m['type'] == 'error'), isNotEmpty);
    expect((await status)['text'], 'failed');
  });

  test('stop after a good turn has no error', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('watch', '''
      den.on("stop", function(event) den.ui.status("stop", event.error and "failed" or "ok") end)
    ''');
    final core = await h.core(extensions: [ext]);
    final status = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'stop');

    await prompt(core, 'hello');

    expect((await status)['text'], 'ok');
  });

  test('shutdown runs when den closes, before its processes are killed', () async {
    final h = Harness.create();
    final mark = '${h.root.path}/shutdown.txt';
    final ext = h.extension(
      'bye',
      '''
      den.on("shutdown", function() den.sleep(200); den.fs.write(${_lua(mark)}, "bye") end)
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(extensions: [ext]);

    await core.close();

    expect(File(mark).readAsStringSync(), 'bye');
  });

  test('a hung shutdown handler does not keep den open', () async {
    final h = Harness.create();
    final ext = h.extension('hang', 'den.on("shutdown", function() den.sleep(60000) end)');
    final core = await h.core(extensions: [ext]);
    final watch = Stopwatch()..start();

    await core.close();

    expect(watch.elapsed, lessThan(shutdownTimeout + const Duration(seconds: 2)));
  });

  test('session_start says whether a person drives the session', () async {
    for (final interactive in [false, true]) {
      final h = Harness.create();
      final ext = h.extension('who', '''
        den.on("session_start", function(event) den.ui.status("who", tostring(event.interactive)) end)
      ''');
      final core = await h.core(extensions: [ext], interactive: interactive);
      expect(core.info['status'], containsPair('who', '$interactive'));
    }
  });
}

/// [s] as a Lua string literal.
String _lua(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
