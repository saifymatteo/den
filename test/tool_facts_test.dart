import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'inner_calls_tui_test.dart' show lines;
import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, pumpTui, submit;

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
      den.tool({ name = "x", description = "X", $luaWords, subject = "{query}", run = function() end })
      den.provider({ name = "spy", context_window = 100000, stream = function(request, emit)
        emit({ type = "text", text = den.json.encode({ request = request, tools = den.tools() }) })
      end })
    ''');
    final core = await h.core(extensions: [ext], provider: 'spy');
    final text = (await prompt(core, 'go')).last['text'];
    expect(text, contains('"name":"x"'));
    expect(text, isNot(anyOf(contains('searched the web'), contains('{query}'))));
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
}
