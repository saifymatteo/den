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

  test('answers of several handlers combine by the rule of the event, and a failed one stops none', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'Looking.',
          'tool_calls': [
            {'id': 'c1', 'name': 'speak', 'input': <String, Object?>{}},
            {'id': 'c2', 'name': 'danger', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
        {'text': 'Bye.'},
      ]);
    // Each answer names its extension, so an answer shows which ones ran before it.
    String answers(String name) =>
        '''
      den.on("prompt", function(e) return { text = e.text .. " $name", note = "note $name" } end)
      den.on("before_turn", function() return "system $name" end)
      den.on("before_turn", function(e) if #e.sent == 0 then return { message = "message $name" } end end)
      den.on("tool_call", function(e)
        den.ui.status("saw " .. e.name, "$name")
        if e.name == "danger" then return { block = "$name" } end
      end)
      den.on("tool_output", function(e) return e.text .. " $name" end)
      den.on("tool_result", function(e) return { content = e.content .. " $name", is_error = e.is_error } end)
      den.on("compact", function(e) return "$name after " .. e.summary end)
    ''';
    const combining = ['prompt', 'before_turn', 'tool_call', 'tool_output', 'tool_result', 'compact'];
    final core = await h.core(
      extensions: [
        h.extension('first', '''
          ${answers('first')}
          den.tool({ name = "speak", description = "Speaks.", parameters = { type = "object" },
            run = function(_, call) call.output("out\\n") return "result" end })
        '''),
        h.extension(
          'broken',
          [for (final event in combining) 'den.on("$event", function() error("no") end)'].join('\n'),
        ),
        h.extension('last', answers('last')),
      ],
    );
    final seen = <Map<String, Object?>>[];
    core.messages.listen(seen.add);
    Iterable<Map<String, Object?>> sent(String type) => seen.where((m) => m['type'] == type);

    await prompt(core, 'hi');
    final answer = core.messages.firstWhere((m) => m['type'] == 'context');
    core.send({'type': 'context'});
    final context = await answer;
    await prompt(core, 'more');
    final compacted = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await compacted;

    // Replace: the next handler gets the changed text or result.
    expect(sent('prompt').first, containsPair('text', 'hi first last'));
    expect(sent('prompt').first, containsPair('notes', ['note first', 'note last']));
    expect([for (final m in sent('tool_result')) m['content']], ['result first last', 'blocked: first first last']);
    // The handlers of the extension that has the tool do not see its output.
    expect([for (final m in sent('tool_output')) m['text']], ['out\n last']);
    // Collect: all answers, in load order.
    final system = [
      for (final part in context['parts'] as List)
        if ('${(part as Map)['text']}'.startsWith('system ')) part['text'],
    ];
    expect(system, ['system first', 'system last']);
    final messages = [
      for (final part in context['parts'] as List)
        if ('${(part as Map)['text']}'.startsWith('message ')) (part['title'], part['text']),
    ];
    expect(messages, [('message · first', 'message first'), ('message · last', 'message last')]);
    // The first block wins (above), and the later handlers still see the call.
    expect(
      [
        for (final m in sent('status'))
          if (m['id'] == 'saw danger') m['text'],
      ],
      ['first', 'last'],
    );
    // The last text wins, and each handler gets the summary of the provider.
    final summary = '${sent('compact').single['summary']}';
    expect(summary, startsWith('last after '));
    expect(summary, isNot(contains('first after')));
    // Each failed handler gives one error for each time that its event came.
    final failed = [for (final m in sent('error')) '${m['message']}'.split(' handler failed').first];
    expect(failed.toSet(), {for (final event in combining) 'broken: $event'});
  });

  for (final (why, code) in [
    ('an error', 'error("no")'),
    // pcall cannot catch the end of the budget.
    ('an endless loop', 'pcall(function() while true do end end)'),
  ]) {
    test('a tool_call handler with block_on_error stops the call after $why', () async {
      final h = Harness.create();
      h.script([
        {
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'bash',
              'input': {'command': 'echo ran > ran.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
      final checks = h.extension('checks', 'den.on("tool_call", function() $code end, { block_on_error = true })');
      final core = await h.core(extensions: [checks]);

      final seen = await prompt(core, 'go');

      final result = seen.singleWhere((m) => m['type'] == 'tool_result');
      expect(result['is_error'], true);
      expect(result['content'], startsWith('blocked: checks failed, and its check must run before this call: '));
      expect(File('${h.workDir}/ran.txt').existsSync(), false);
      expect(
        [
          for (final m in seen)
            if (m['type'] == 'error') m['message'],
        ],
        [startsWith('checks: tool_call handler failed')],
      );
    });
  }

  test('block_on_error is only for tool_call', () async {
    final h = Harness.create();
    final wrong = h.extension('wrong', 'den.on("stop", function() end, { block_on_error = true })');

    final core = await h.core(extensions: [wrong]);

    expect(core.info['warnings'], [contains('block_on_error is only for tool_call')]);
  });

  test('titled parts of before_turn join the system prompt in order, and a wrong one gives an error', () async {
    final h = Harness.create(context: false);
    final mirror = h.extension('mirror', '''
      den.provider({ name = "mirror", context_window = 100000, stream = function(request, emit)
        emit({ type = "text", text = request.system })
      end })
    ''');
    final rules = h.extension('rules', '''
      den.on("before_turn", function() return "As one text." end)
      den.on("before_turn", function() return { parts = {
        { title = "first", text = "Rule one." }, { title = "empty", text = "" }, { title = "a\\27[31m\\nb", text = "Rule two." },
      } } end)
      den.on("before_turn", function() return { parts = {} } end)
      den.on("before_turn", function() return { parts = { { title = "good", text = "Lost." }, { text = "No title." } } } end)
      den.on("before_turn", function() return { parts = "text" } end)
    ''');
    final core = await h.core(extensions: [mirror, rules], provider: 'mirror');

    final seen = await prompt(core, 'hi');

    expect(seen.last['text'], endsWith('\n\nAs one text.\n\nRule one.\n\nRule two.'));
    expect(seen.last['text'], isNot(contains('Lost.')));
    expect([
      for (final m in seen)
        if (m['type'] == 'error') m['message'],
    ], List.filled(2, 'rules: before_turn handler failed: parts must be a list of {title, text}'));
    final answer = core.messages.firstWhere((m) => m['type'] == 'context');
    core.send({'type': 'context'});
    final titles = [for (final part in (await answer)['parts'] as List) '${(part as Map)['title']}'];
    expect(titles.where((t) => t.startsWith('system · rules')), [
      'system · rules',
      'system · rules · first',
      'system · rules · a [31m b',
    ]);
  });

  group('session_start says whether someone drives the session, and whether den owns the terminal', () {
    String who(Harness h) => h.extension('who', '''
      local who
      den.on("session_start", function(event)
        who = "driven " .. tostring(event.interactive) .. ", terminal " .. tostring(event.terminal)
        den.ui.status("who", who)
      end)
      den.command("who", function() return who end)
    ''');

    for (final (interactive, terminal, expected) in [
      (false, null, 'driven false, terminal false'),
      (true, null, 'driven true, terminal true'),
      (true, false, 'driven true, terminal false'),
    ]) {
      test('interactive: $interactive, terminal: $terminal', () async {
        final h = Harness.create();
        final core = await h.core(extensions: [who(h)], interactive: interactive, terminal: terminal);
        expect(core.info['status'], containsPair('who', expected));
      });
    }

    test('den -p', () async {
      final h = Harness.create();
      final (code, out, err) = await h.cli(['--provider', 'echo', '-e', who(h), '-p', '/who']);
      expect(code, 0, reason: err);
      expect(out, contains('driven false, terminal false'));
    });
  });
}

/// [s] as a Lua string literal.
String _lua(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
