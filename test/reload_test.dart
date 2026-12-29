import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'commands_test.dart' show commands;
import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// Runs `/reload` and returns its messages up to `command_end`.
Future<List<Map<String, Object?>>> reload(Core core) async {
  final seen = <Map<String, Object?>>[];
  final sub = core.messages.listen(seen.add);
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': 'reload', 'args': ''});
  await done;
  await sub.cancel();
  return seen;
}

void main() {
  test('/reload runs the changed extension and the session goes on', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    final ext = h.extension('mine', '''
      den.command("old", function() end)
      den.on("session_start", function() den.ui.status("a", "old") den.ui.style({ reply = { time = true } }) end)
    ''');
    final core = await h.core(extensions: [ext]);
    await prompt(core, 'first');
    final id = core.log.sessionId;

    h.extension('mine', '''
      den.command("fresh", function() end)
      den.on("session_start", function(e)
        den.ui.status("b", tostring(e.resumed) .. " " .. #e.history .. " " .. e.session_id)
      end)
    ''');
    final seen = await reload(core);

    expect(seen.where((m) => m['type'] == 'error'), isEmpty);
    expect(seen.last['text'], matches(r'^Reloaded \d+ extensions\.$'));
    expect(core.info['status'], {'b': 'true 2 $id'});
    expect(core.info['style'], isEmpty);
    // A client that follows the messages ends in the same state.
    expect(seen, contains(allOf(containsPair('type', 'status'), containsPair('id', 'a'), containsPair('text', null))));
    expect((await commands(core)).keys, allOf(contains('fresh'), isNot(contains('old'))));

    await prompt(core, 'second');
    expect(core.log.sessionId, id);
    expect(
      [
        for (final e in h.entries)
          if (e['type'] == 'user') (e['data'] as Map)['text'],
      ],
      ['first', 'second'],
    );
  });

  test('/reload with a broken extension keeps the old ones', () async {
    final h = Harness.create();
    final ext = h.extension('mine', '''
      den.command("old", function() return "works" end)
      den.on("session_start", function() den.ui.status("a", "old") end)
    ''');
    final core = await h.core(extensions: [ext]);

    h.extension('mine', 'den.command("fresh", function(');
    final seen = await reload(core);

    final error = seen.singleWhere((m) => m['type'] == 'error')['message'];
    expect(error, allOf(startsWith('/reload: '), contains('mine'), contains('the old extensions stay')));
    expect(core.info['status'], {'a': 'old'});
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'old', 'args': ''});
    expect((await done)['text'], 'works');
  });

  test('/reload without the current provider keeps the old extensions', () async {
    final h = Harness.create();
    String source(String name) => 'den.provider({ name = "$name", context_window = 1000, stream = function() end })';
    final ext = h.extension('mine', source('one'));
    final core = await h.core(extensions: [ext], provider: 'one');

    h.extension('mine', source('two'));
    final seen = await reload(core);

    expect(seen.singleWhere((m) => m['type'] == 'error')['message'], contains('provider "one" is gone'));
    expect(core.registry.providers, contains('one'));
  });

  test('/reload fires shutdown, stops the old servers and reads .env again', () async {
    final h = Harness.create();
    final env = File('${h.dataDir}/.env')..writeAsStringSync('RELOAD_VALUE=before\n');
    final ext = h.extension(
      'mine',
      '''
      den.on("session_start", function()
        den.ui.status("url", den.http.serve({ handler = function() end }).url)
        den.ui.status("value", den.env("RELOAD_VALUE"))
      end)
      den.on("shutdown", function() den.fs.write("stopped", "yes") end)
    ''',
      capabilities: ['env', 'fs', 'http.serve'],
    );
    final core = await h.core(extensions: [ext]);
    final old = Uri.parse('${(core.info['status'] as Map)['url']}');

    env.writeAsStringSync('RELOAD_VALUE=after\n');
    await reload(core);

    expect(core.info['status'], containsPair('value', 'after'));
    expect(File('${h.workDir}/stopped').existsSync(), isTrue);
    final client = HttpClient();
    addTearDown(client.close);
    await expectLater(client.getUrl(old), throwsA(isA<SocketException>()));
  });

  test('an extra extension replaces the bundled one of the same name', () async {
    final h = Harness.create();
    final ext = h.extension('bash', '''
      den.tool({ name = "bash", description = "mine", run = function() return "" end })
    ''');

    final core = await h.core(extensions: [ext]);

    expect(core.registry.tools['bash']!.description, 'mine');
  });

  test('what shutdown returns before a reload comes back to the same extension only', () async {
    final h = Harness.create();
    String source(String name) =>
        '''
      den.on("shutdown", function(e) return e.reason == "reload" and { note = "from $name" } or nil end)
      den.on("session_start", function(e) den.ui.status("$name", e.kept and e.kept.note or "nothing") end)
    ''';
    final core = await h.core(extensions: [h.extension('a', source('a')), h.extension('b', source('b'))]);
    expect(core.info['status'], {'a': 'nothing', 'b': 'nothing'});
    await reload(core);
    expect(core.info['status'], {'a': 'from a', 'b': 'from b'});
  });
}
