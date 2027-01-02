import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'inner_calls_tui_test.dart' show lines;
import 'support/harness.dart';
import 'tui_test.dart' show ctrl, ctrlO, pumpTui, submit;

/// A reply with a call of [name] for each of [inputs], then one without.
List<Map<String, Object?>> callsOf(String name, List<Map<String, Object?>> inputs) => [
  {
    'tool_calls': [
      for (final (i, input) in inputs.indexed) {'id': 'c$i', 'name': name, 'input': input},
    ],
  },
  {'text': 'Done.'},
];

/// The `tools` of the answer to a client that asks for the session.
Future<Map<Object?, Object?>> toolsOf(Core core) async {
  final session = core.messages.firstWhere((m) => m['type'] == 'session');
  core.send({'type': 'session'});
  return (await session)['tools'] as Map;
}

const words = {'verb': 'searched the web', 'one': 'time', 'many': 'times'};
const luaWords = 'words = { verb = "searched the web", one = "time", many = "times" }';

void main() {
  test('a client gets whether a tool is top level and whether its result starts open', () async {
    final h = Harness.create();
    final ext = h.extension('ask', '''
      den.tool({ name = "ask", top_level = true, open = true, run = function() end })
      den.tool({ name = "quiet", top_level = false, open = false, run = function() end })
    ''');
    final tools = await toolsOf(await h.core(extensions: [ext]));

    expect(tools['ask'], {'top_level': true, 'open': true});
    expect(tools['quiet'], {'top_level': false, 'open': false});
    expect(
      [
        for (final MapEntry(key: name, value: facts) in tools.entries)
          if ((facts as Map)['top_level'] == true) name,
      ],
      ['ask'],
      reason: 'den itself makes none top level',
    );
  });

  test('a client gets the words and the subject of each loaded tool in `session`', () async {
    final h = Harness.create();
    final ext = h.extension('web', '''
      den.tool({ name = "one", $luaWords, subject = "{query}", run = function() end })
      den.tool({ name = "list", subject = { "{a} in {b}", "all" }, run = function() end })
    ''');
    final tools = await toolsOf(await h.core(extensions: [ext]));

    expect(tools['one'], {
      'words': words,
      'subject': ['{query}'],
    });
    expect(tools['list'], {
      'subject': ['{a} in {b}', 'all'],
    });
    expect(tools['read'], isEmpty);
  });

  test('clients get the facts again when tools come or go, in one message, and after a reload', () async {
    final h = Harness.create();
    final ext = h.extension('late', '''
      den.key("alt+a", function()
        den.tool({ name = "late", $luaWords, run = function() end })
        den.tool({ name = "later", run = function() end })
      end)
      den.key("alt+r", function() den.remove_tool("late") end)
    ''');
    final core = await h.core(extensions: [ext]);
    final seen = <Map<Object?, Object?>>[];
    core.messages.where((m) => m['type'] == 'tools').listen((m) => seen.add(m['tools'] as Map));
    Future<void> after(Map<String, Object?> message) async {
      final next = core.messages.firstWhere((m) => m['type'] == 'tools');
      core.send(message);
      await next.timeout(const Duration(seconds: 10));
      await pumpEventQueue();
    }

    await after({'type': 'key', 'key': 'alt+a'});
    expect(seen.single, allOf(containsPair('late', {'words': words}), containsPair('later', isEmpty)));
    expect(seen.single, contains('read'));

    await after({'type': 'key', 'key': 'alt+r'});
    expect(seen.last, allOf(isNot(contains('late')), contains('later')));

    await after({'type': 'command', 'name': 'reload'});
    expect(seen, hasLength(3));
    expect(seen.last, allOf(isNot(contains('later')), contains('read')));
  });

  test('a wrong value gives an error that names the field', () async {
    final h = Harness.create();
    const wrong = {
      'words = "searched"': 'den.tool: words must be a table with names',
      'words = { "searched", "time", "times" }': 'den.tool: words must be a table with names',
      'words = { verb = "searched", one = "time" }': 'den.tool: words.many must be a text of one line',
      'words = { verb = "a\\nb", one = "time", many = "times" }': 'den.tool: words.verb must be a text of one line',
      'words = { verb = "a", one = "b", many = "c", two = "d" }': 'den.tool: words has an unknown field "two"',
      'subject = 1': 'den.tool: subject must be a template of one line, or a list of them',
      'subject = {}': 'den.tool: subject must be a template of one line, or a list of them',
      'subject = { "{a}", "" }': 'den.tool: subject must be a template of one line, or a list of them',
      'top_level = "yes"': 'den.tool: top_level must be true or false',
      'open = 1': 'den.tool: open must be true or false',
    };
    for (final MapEntry(key: field, value: problem) in wrong.entries) {
      final ext = h.extension('wrong', 'den.tool({ name = "x", $field, run = function() end })');
      final warnings = (await h.core(extensions: [ext])).info['warnings'];
      expect('$warnings', contains(problem), reason: field);
    }
  });

  test('the model and other extensions get nothing of the facts', () async {
    final h = Harness.create();
    final ext = h.extension('spy', '''
      den.tool({ name = "x", description = "X", $luaWords, subject = "{query}",
        top_level = true, open = true, run = function() end })
      den.provider({ name = "spy", context_window = 100000, stream = function(request, emit)
        emit({ type = "text", text = den.json.encode({ request = request, tools = den.tools() }) })
      end })
    ''');
    final core = await h.core(extensions: [ext], provider: 'spy');
    final text = (await prompt(core, 'go')).last['text'];
    expect(text, contains('"name":"x"'));
    expect(text, isNot(anyOf(contains('searched the web'), contains('{query}'), contains('top_level'))));
  });

  test('a tool that names nothing shows its first text argument, and JSON only without one', () async {
    final h = Harness.create()
      ..script(
        callsOf('plain', [
          {'count': 2, 'empty': ' ', 'query': '\n first line\nsecond', 'other': 'x'},
          {
            'count': 2,
            'tags': <Object?>['a'],
          },
          {'query': 'a\u001b[31mb'},
        ]),
      );
    final core = await h.core(extensions: [h.extension('plain', 'den.tool({ name = "plain", run = function() end })')]);

    await testNocterm('plain', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'go');
      expect(lines(tester, 'alled 3 tools'), hasLength(1));
      await ctrlO(tester);
      expect(lines(tester, '✓ plain').map((line) => line.split('✓ ').last), [
        'plain first line',
        'plain {"count":2,"tags":["a"]}',
        'plain a [31mb',
      ]);
    });
  });

  test('the words and the subject of a tool show in the transcript, live and after a resume', () async {
    final h = Harness.create()
      ..script(
        callsOf('web', [
          {'query': 'den\nmore', 'site': 'x.dev'},
          {'query': 'lua', 'site': ''},
          {
            'pages': 3,
            'urls': ['a', 'b'],
          },
          {'note': 'plain text'},
        ]),
      );
    const subject = 'subject = { "{query} on {site}", "{query}", "{pages} of {urls}" }';
    String source(String words) => 'den.tool({ name = "web", $words, $subject, run = function() end })';
    final live = await h.core(extensions: [h.extension('web', source(luaWords))]);

    Future<void> check(NoctermTester tester, String line) async {
      expect(tester.terminalState, containsText(line));
      await ctrlO(tester);
      expect(lines(tester, '✓ web').map((line) => line.split('✓ ').last), [
        'web den on x.dev',
        'web lua',
        'web 3 of ["a","b"]',
        'web plain text',
      ]);
    }

    await testNocterm('live', (tester) async {
      await pumpTui(tester, live);
      await submit(tester, live, 'go');
      await check(tester, 'Searched the web 4 times');
    });
    final id = live.log.sessionId;
    await live.close();

    // The new version of the extension has other words.
    final ext = h.extension('web', source('words = { verb = "looked up", one = "page", many = "pages" }'));
    final resumed = await h.core(extensions: [ext], resume: id);
    await testNocterm('resumed', (tester) async {
      await pumpTui(tester, resumed);
      await check(tester, 'Looked up 4 pages');
    });
  });

  test('an inner call shows its subject, and /tree that of a call', () async {
    final h = Harness.create()
      ..script(
        callsOf('outer', [
          <String, Object?>{'a': 'x', 'b': 'shown'},
        ]),
      );
    final ext = h.extension(
      'caller',
      '''
      den.tool({ name = "deep", subject = "for {who}", run = function() end })
      den.tool({ name = "outer", subject = "{b}", run = function(_, call) call.run("deep", { what = "x", who = "me" }) end })
    ''',
      capabilities: ['tools'],
    );
    final core = await h.core(extensions: [ext]);

    await testNocterm('inner', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'go');
      await ctrlO(tester);
      expect(lines(tester, '✓ deep').single, endsWith('✓ deep for me'));

      final tree = core.messages.firstWhere((m) => m['type'] == 'tree');
      await tester.enterText('/tree');
      await tester.sendEnter();
      await tree;
      await tester.pump();
      // The filter that shows tools too.
      await ctrlO(tester);
      await ctrlO(tester);
      expect(lines(tester, 'outer shown'), isNotEmpty);
    });
  });

  test('the words of a tool that comes later show at once', () async {
    final h = Harness.create()
      ..script(
        callsOf('late', [
          {'id': 7},
          {'id': 8},
        ]),
      );
    final ext = h.extension('late', '''
      den.key("alt+a", function()
        den.tool({ name = "late", $luaWords, subject = "number {id}", run = function() end })
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    await testNocterm('late', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'go');
      expect(lines(tester, 'alled 2 tools'), hasLength(1));

      final tools = core.messages.firstWhere((m) => m['type'] == 'tools');
      core.send({'type': 'key', 'key': 'alt+a'});
      await tools;
      await tester.pump();
      expect(tester.terminalState, containsText('Searched the web 2 times'));
      await ctrlO(tester);
      expect(tester.terminalState, containsText('late number 7'));
    });
  });

  group('the option Top-level tools', () {
    const key = 'top_level_tools';
    const tools = '''
      den.tool({ name = "ask", top_level = true, run = function() return "yes" end })
      den.tool({ name = "plain", run = function() return "ok" end })
    ''';

    File file(Harness h) => File('${h.dataDir}/settings.json');

    /// What `settings.json` has for the option.
    Object? saved(Harness h) => switch (jsonDecode(file(h).readAsStringSync())) {
      {'options': {'den': {key: final value}}} => value,
      _ => null,
    };

    void save(Harness h, Map<String, bool> value) => file(h).writeAsStringSync(
      jsonEncode({
        'options': {
          'den': {key: value},
        },
      }),
    );

    Map<String, Object?> set(Object? value, {bool apply = true}) => {
      'type': 'settings',
      'set': [
        {'extension': 'den', 'key': key, 'value': value},
      ],
      'apply': apply,
    };

    Future<Map<Object?, Object?>> option(Core core) async {
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      core.send({'type': 'settings'});
      return ((await listed)['settings'] as List).cast<Map<Object?, Object?>>().singleWhere((s) => s['key'] == key);
    }

    bool topLevel(Map<Object?, Object?> tools, String name) => (tools[name] as Map)['top_level'] == true;

    test('has every loaded tool, and the defaults of the extensions', () async {
      final h = Harness.create();
      final ext = h.extension(
        'mine',
        '$tools den.key("alt+a", function() den.tool({ name = "late", run = print }) end)',
      );
      final core = await h.core(extensions: [ext]);
      expect(
        await option(core),
        allOf(
          containsPair('type', 'tools'),
          containsPair('choices', allOf(containsAll(['ask', 'plain', 'read', 'bash']), isNot(contains('late')))),
          containsPair('default', {'ask': true}),
          containsPair('value', {'ask': true}),
        ),
      );
      final came = core.messages.firstWhere((m) => m['type'] == 'tools');
      core.send({'type': 'key', 'key': 'alt+a'});
      await came;
      expect((await option(core))['choices'], contains('late'), reason: 'as the tools of an MCP server');
    });

    test('the choice of the user wins, and clients get it at once, also while the menu is open', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('mine', tools)]);
      for (final apply in [false, true]) {
        final changed = core.messages.firstWhere((m) => m['type'] == 'tools');
        core.send(set({'ask': apply, 'plain': !apply}, apply: apply));
        final now = (await changed.timeout(const Duration(seconds: 10)))['tools'] as Map;
        expect((topLevel(now, 'ask'), topLevel(now, 'plain')), (apply, !apply));
        expect(topLevel(await toolsOf(core), 'plain'), !apply);
      }
    });

    test('a saved choice counts at the start, and a change by hand after another change', () async {
      final h = Harness.create();
      save(h, {'ask': false, 'plain': true});
      final core = await h.core(extensions: [h.extension('mine', tools)]);
      final now = await toolsOf(core);
      expect((topLevel(now, 'ask'), topLevel(now, 'plain')), (false, true));
      expect((await option(core))['value'], {'ask': false, 'plain': true});

      save(h, {'ask': false});
      final changed = core.messages.firstWhere((m) => m['type'] == 'tools');
      core.send({
        'type': 'settings',
        'set': [
          {'extension': 'den', 'key': 'icons', 'value': true},
        ],
      });
      expect(topLevel((await changed.timeout(const Duration(seconds: 10)))['tools'] as Map, 'plain'), isFalse);
    });

    test('the file holds only what differs from the default, and keeps a tool that is not loaded', () async {
      final h = Harness.create();
      save(h, {'gone': false, 'away': true});
      final core = await h.core(extensions: [h.extension('mine', tools)]);
      expect((await option(core))['value'], {'ask': true, 'gone': false, 'away': true});

      core.send(set({'ask': false, 'plain': true, 'read': false, 'gone': false, 'away': true}, apply: false));
      expect(saved(h), {'ask': false, 'plain': true, 'gone': false, 'away': true});
      core.send(set({'ask': true, 'plain': false, 'gone': false, 'away': true}, apply: false));
      expect(saved(h), {'gone': false, 'away': true});
      core.send(set({'ask': true}, apply: false));
      expect(saved(h), isNull);
    });

    test('a default of a tool that goes away while the menu is open is not saved as a choice', () async {
      final h = Harness.create();
      save(h, {'gone': true});
      final ext = h.extension('mine', '$tools den.key("alt+r", function() den.remove_tool("ask") end)');
      final core = await h.core(extensions: [ext]);
      // The menu sends all that it shows, and all again when it closes.
      const shown = {'ask': true, 'gone': true, 'plain': true};
      core.send(set(shown, apply: false));
      expect(saved(h), {'gone': true, 'plain': true});

      final went = core.messages.firstWhere((m) => m['type'] == 'tools' && !(m['tools'] as Map).containsKey('ask'));
      core.send({'type': 'key', 'key': 'alt+r'});
      await went.timeout(const Duration(seconds: 10));
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send(set(shown));
      await done;
      expect(saved(h), {'gone': true, 'plain': true});
    });

    test('refuses a value that does not fit, and leaves out wrong entries of the file', () async {
      final h = Harness.create();
      file(h).writeAsStringSync('{"options": {"den": {"$key": {"ask": "no", "plain": true, "": true}}}}');
      final core = await h.core(extensions: [h.extension('mine', tools)]);
      expect((await option(core))['value'], {'ask': true, 'plain': true});
      for (final wrong in [
        ['ask'],
        {'ask': 1},
        {'': true},
      ]) {
        final error = core.messages.firstWhere((m) => m['type'] == 'error');
        core.send(set(wrong, apply: false));
        expect((await error)['message'], contains('does not fit Top-level tools'));
      }
    });

    test('an extension cannot have an option of this type', () async {
      final h = Harness.create();
      final ext = h.extension('mine', 'den.setting("x", { type = "tools", default = {} })');
      expect('${(await h.core(extensions: [ext])).info['warnings']}', contains('unknown type: tools'));
    });

    test('/settings shows a checklist; a change moves the rows at once, and the file follows', () async {
      final h = Harness.create();
      save(h, {'gone': true});
      h.script(callsOf('plain', [<String, Object?>{}, <String, Object?>{}]));
      final core = await h.core(extensions: [h.extension('mine', tools)]);
      await testNocterm('checklist', size: const Size(80, 50), (tester) async {
        String screen() => tester.terminalState.getText();
        Future<void> press(Future<void> Function() key) async {
          final changed = core.messages.firstWhere((m) => m['type'] == 'tools');
          await key();
          await changed.timeout(const Duration(seconds: 10));
          await tester.pump();
        }

        Future<void> clear(String typed) async {
          for (var i = 0; i < typed.length; i++) {
            await tester.sendBackspace();
          }
        }

        await pumpTui(tester, core);
        await submit(tester, core, 'go');
        expect(screen(), contains('Called 2 tools'));

        final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
        await tester.enterText('/settings');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        await tester.enterText('top-level');
        expect(screen(), matches(RegExp(r'› den · Top-level tools +ask, gone')));
        await tester.sendEnter();
        expect(screen(), allOf(contains('[x] ask'), contains('[ ] bash'), contains('enter turns on or off')));

        await tester.enterText('plain');
        await press(tester.sendEnter);
        expect(screen(), allOf(contains('› [x] plain'), contains('✓ plain {}'), isNot(contains('Called 2 tools'))));
        expect(saved(h), {'gone': true, 'plain': true});
        await press(tester.sendEnter);
        expect(screen(), allOf(contains('› [ ] plain'), contains('Called 2 tools')));
        expect(saved(h), {'gone': true});

        await clear('plain');
        await tester.enterText('ask');
        await press(tester.sendEnter);
        expect(saved(h), {'gone': true, 'ask': false});

        await clear('ask');
        await tester.enterText('gone');
        expect(screen(), matches(RegExp(r'› \[x\] gone +tool not loaded')));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
        expect(screen(), contains('ctrl+d again removes gone'));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
        expect(saved(h), {'ask': false});

        await tester.sendEscape();
        expect(screen(), matches(RegExp(r'› Top-level tools +none')));
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEscape();
        await tester.sendEscape();
        expect((await done)['text'], 'Saved the settings.', reason: 'no reload');
        expect(saved(h), {'ask': false});
      });
    });
  });
}
