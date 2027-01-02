import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'den_test_test.dart' show passes;
import 'support/harness.dart';

/// A tool `outer` whose function has the Lua [body], with `input` and `call`.
String outer(String body) =>
    'den.tool({ name = "outer", description = "Calls tools", run = function(input, call)\n$body\nend })\n';

/// One call of `outer`, then a reply.
final List<Map<String, Object?>> script = [
  {
    'tool_calls': [
      {'id': 'c1', 'name': 'outer', 'input': <String, Object?>{}},
    ],
  },
  {'text': 'Done.'},
];

/// The result of the call that the model made, as it gets it.
Map<Object?, Object?> resultOfOuter(Harness h) =>
    h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;

/// The data of the entries of [type].
List<Object?> logged(Harness h, String type) => [
  for (final e in h.entries)
    if (e['type'] == type) e['data'],
];

void main() {
  test('an inner call runs the handlers, and only the calling tool gets its result', () async {
    final h = Harness.create(context: false)
      ..file('a.txt', 'the key is 1234')
      ..script(script);
    final ext = h.extension(
      'caller',
      outer('''
      local read = call.run("read", { path = "a.txt" })
      local secret = call.run("read", { path = ".env" })
      local wrong = call.run("nope")
      call.output(den.json.encode({ read, secret, wrong }))
      return "read " .. #read.content .. " bytes"
    '''),
      capabilities: ['tools'],
    );
    final guard = h.extension('guard', '''
      den.on("tool_call", function(e) if e.input.path == ".env" then return { block = "a secret" } end end)
      den.on("tool_result", function(e)
        if e.parent == "c1" then return { content = e.content:gsub("%d+", "****"), is_error = e.is_error } end
      end)
    ''');
    final core = await h.core(extensions: [ext, guard]);

    final seen = await prompt(core, 'go');

    expect(seen.last, {'type': 'turn_end', 'text': 'Done.', 'stop_reason': 'end_turn'});
    expect(jsonDecode('${seen.singleWhere((m) => m['type'] == 'tool_output')['text']}'), [
      {'content': 'the key is ****', 'is_error': false},
      {'content': 'blocked: a secret', 'is_error': true},
      {'content': 'unknown tool "nope"', 'is_error': true},
    ]);
    expect(
      [
        for (final m in seen)
          if (m['type'] == 'tool_call' || m['type'] == 'tool_result') (m['type'], m['id'], m['parent']),
      ],
      [
        ('tool_call', 'c1', null),
        for (final id in ['c1.1', 'c1.2', 'c1.3']) ...[('tool_call', id, 'c1'), ('tool_result', id, 'c1')],
        ('tool_result', 'c1', null),
      ],
    );
    expect(logged(h, 'inner_call').first, {
      'id': 'c1.1',
      'name': 'read',
      'input': {'path': 'a.txt'},
      'parent': 'c1',
    });
    expect(logged(h, 'inner_result').first, {
      'id': 'c1.1',
      'parent': 'c1',
      'content': 'the key is ****',
      'is_error': false,
    });
    // What the model gets.
    final history = deriveHistory(h.entries);
    expect(history.map((m) => m['role']), ['user', 'assistant', 'tool', 'assistant']);
    expect(history[1]['content'], hasLength(1));
    expect(history[2]['content'], [
      {'type': 'tool_result', 'id': 'c1', 'content': 'read 15 bytes', 'is_error': false},
    ]);
  });

  test('a client that joins or resumes gets the inner calls at their place', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script(script);
    final ext = h.extension('caller', outer('return call.run("read", { path = "a.txt" })'), capabilities: ['tools']);
    final first = await h.core(extensions: [ext]);
    await prompt(first, 'go');
    final id = first.log.sessionId;
    await first.close();

    final core = await h.core(extensions: [ext], resume: id);

    final types = [for (final e in core.info['transcript'] as List) (e as Map)['type']];
    expect(types, containsAllInOrder(['tool_call', 'inner_call', 'inner_result', 'tool_result']));
    expect(resultOfOuter(h)['content'], 'alpha');
  });

  test('call.run_all makes calls at the same time and keeps their order', () async {
    final h = Harness.create()..script(script);
    // `first` ends only when `second` runs.
    final ext = h.extension(
      'caller',
      '''
      local started = false
      den.tool({ name = "first", run = function()
        while not started do den.sleep(1) end
        return "one"
      end })
      den.tool({ name = "second", run = function(input) started = true return input.text end })
      ${outer('''
        local results = call.run_all({ { name = "first" }, { name = "second", input = { text = "two" } } })
        return results[1].content .. ", " .. results[2].content .. ", " .. #call.run_all({})
      ''')}
    ''',
      capabilities: ['tools'],
    );
    final core = await h.core(extensions: [ext]);

    await prompt(core, 'go');

    expect(resultOfOuter(h)['content'], 'one, two, 0');
  });

  test('a cancel kills the processes of inner calls, and the tool makes no more calls', () async {
    final h = Harness.create()
      ..file('hang.dart', '''
        import 'dart:io';
        void main() {
          print('up');
          stdin.readLineSync();
        }
      ''')
      ..script(script);
    final ext = h.extension(
      'caller',
      '''
      den.tool({ name = "hang", run = function(_, call)
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "hang.dart" }, lines = true })
        local event = p:read()
        call.output("up")
        while not event.exit do event = p:read() end
        return "killed"
      end })
      ${outer('''
        local _, stopped = pcall(call.run_all, { { name = "hang" }, { name = "hang" } })
        local _, refused = pcall(call.run, "read", { path = "a.txt" })
        return stopped .. " / " .. refused
      ''')}
    ''',
      capabilities: ['tools', 'proc'],
    );
    final core = await h.core(extensions: [ext]);
    var up = 0;
    core.messages.where((m) => m['type'] == 'tool_output').listen((_) {
      if (++up == 2) core.send({'type': 'cancel'});
    });

    final seen = await prompt(core, 'go');

    expect(seen.last['type'], 'turn_end');
    expect([for (final data in logged(h, 'inner_result')) (data as Map)['content']], ['killed', 'killed']);
    expect(logged(h, 'inner_call'), hasLength(2));
    expect('${resultOfOuter(h)['content']}'.split(' / '), everyElement(endsWith('cancelled')));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('--tools limits inner calls too', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script(script);
    final ext = h.extension(
      'caller',
      outer('''
      return call.run("read", { path = "a.txt" }).content .. ", " .. call.run("write", { path = "b.txt", content = "x" }).content
    '''),
      capabilities: ['tools'],
    );

    final (code, _, err) = await h.cli([
      ...['--provider', 'echo', '--extension', ext],
      ...['--tools', 'outer,read', '-p', 'go'],
    ]);

    expect(code, 0, reason: err);
    expect(resultOfOuter(h)['content'], 'alpha, unknown tool "write"');
    expect(File('${h.workDir}/b.txt').existsSync(), isFalse);
  });

  test('a call waits for the inner calls that it left behind, and takes none after its end', () async {
    final h = Harness.create()..script(script);
    final ext = h.extension(
      'caller',
      '''
      local kept
      den.tool({ name = "slow", run = function() den.sleep(50) return "slow" end })
      ${outer('''
        kept = call
        den.task(function() call.run("slow") end)
        den.sleep(1)
        return "early"
      ''')}
      den.command("late", function() return select(2, pcall(kept.run, "slow")) end)
    ''',
      capabilities: ['tools'],
    );
    final core = await h.core(extensions: [ext]);

    await prompt(core, 'go');

    final types = [for (final e in h.entries) e['type']];
    expect(types.indexOf('inner_result'), lessThan(types.indexOf('tool_result')));
    expect(types, contains('inner_result'));
    final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'late'});
    expect((await end)['text'], endsWith('call.run: this tool call is over'));
  });

  test('den.tools lists the tools that an extension can call, by name', () async {
    final h = Harness.create();
    final ext = h.extension('lister', '''
      den.tool({ name = "zoom", description = "Zooms", parameters = { type = "object", required = den.json.decode("[]") },
        run = function() end })
      den.tool({ name = "bare", run = function() end })
      den.tool({ name = "hidden", run = function() end })
      den.command("tools", function() return den.json.encode(den.tools()) end)
    ''');

    final (code, out, err) = await h.cli([
      ...['--provider', 'echo', '--extension', ext],
      ...['--tools', 'zoom,bare', '-p', '/tools'],
    ]);

    expect(code, 0, reason: err);
    expect(jsonDecode(out), [
      {'name': 'bare', 'description': '', 'parameters': null},
      {
        'name': 'zoom',
        'description': 'Zooms',
        'parameters': {'type': 'object', 'required': <Object?>[]},
      },
    ]);
  });

  test('a wrong call raises an error and runs nothing', () async {
    final h = Harness.create()..script(script);
    final ext = h.extension(
      'caller',
      outer('''
      local problems = {}
      for _, calls in ipairs({ { { input = {} } }, { { name = "read" }, { name = "read", input = "a.txt" } }, "read" }) do
        problems[#problems + 1] = select(2, pcall(call.run_all, calls)):match("call%.run: (.*)")
      end
      return table.concat(problems, "\\n")
    '''),
      capabilities: ['tools'],
    );
    final core = await h.core(extensions: [ext]);

    await prompt(core, 'go');

    expect(
      '${resultOfOuter(h)['content']}'.split('\n'),
      List.filled(3, 'a call needs a name, a text, and its input must be a table with names'),
    );
    expect(logged(h, 'inner_call'), isEmpty);
  });

  test('den test: test.tool runs the inner calls of a tool, with their handlers', () async {
    await passes(
      '''
      den.tool({ name = "low", run = function(input) return input.text end })
      den.on("tool_result", function(e) return { content = e.content:upper() } end)
      ${outer('return call.run("low", { text = input.text }).content .. "!"')}
      ''',
      '''
      test("calls", function()
        test.equal(test.tool("outer", { text = "hi" }), { content = "HI!", is_error = false })
        test.equal(test.messages("tool_call")[1].name, "low")
      end)
      ''',
      capabilities: ['tools'],
    );
  });
}
