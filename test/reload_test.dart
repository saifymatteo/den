import 'dart:convert';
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
    expect(seen.where((m) => m['type'] == 'work').map((m) => m['kind']), [
      'reload',
      null,
    ], reason: 'its work ended too');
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

  test('a record comes back to its extension only: after a reload, a restart, a fork and on its branch', () async {
    final h = Harness.create()
      ..script([
        {'text': 'One.'},
        {'text': 'Two.'},
      ]);
    String source(String name) =>
        '''
      local function show(e) den.ui.status("$name", #e.records .. " " .. den.json.encode(e.records[#e.records] or {})) end
      den.on("session_start", show)
      den.on("branch", show)
      den.on("before_turn", function(e) den.record({ from = "$name", prompt = e.prompt, list = den.json.decode("[]") }) end)
    ''';
    final dirs = [h.extension('a', source('a')), h.extension('b', source('b'))];
    var core = await h.core(extensions: dirs);
    expect(core.info['status'], {'a': '0 {}', 'b': '0 {}'});
    await prompt(core, 'one');
    await prompt(core, 'two');
    Map<String, String> want(int n, String text) => {
      for (final name in ['a', 'b']) name: '$n {"from":"$name","list":[],"prompt":"$text"}',
    };

    final seen = await reload(core);
    expect(core.info['status'], want(2, 'two'));
    expect(jsonEncode(seen), isNot(contains('"record"')));
    final id = core.log.sessionId;
    await core.close();
    core = await h.core(extensions: dirs, resume: id);
    expect(core.info['status'], want(2, 'two'));
    expect(jsonEncode(core.info['transcript']), isNot(contains('"record"')));
    expect(jsonEncode(deriveHistory(core.log.path)), isNot(contains('from')));

    Future<void> run(Map<String, Object?> message) async {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send(message);
      await done;
    }

    final second = core.log.entries.lastWhere((e) => e['type'] == 'user')['id'];
    await run({'type': 'tree', 'go': second});
    expect(core.info['status'], want(1, 'one'));
    await run({'type': 'command', 'name': 'fork'});
    expect(core.info['status'], want(1, 'one'));
    await run({'type': 'command', 'name': 'new'});
    expect(core.info['status'], {'a': '0 {}', 'b': '0 {}'});
  });
}
