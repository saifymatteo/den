import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  commandTests();
  test('den -p with the echo provider prints the scripted answer', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hello from echo.'},
      ]);

    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);

    expect(err, isEmpty);
    expect(code, 0);
    expect(out, 'Hello from echo.\n');
  });

  test('den -p prints status items to stderr when they change', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Done.'},
      ]);
    final ext = h.extension('job', '''
      den.on("before_turn", function()
        den.ui.status("job", "busy")
        den.ui.status("job", "busy")
        den.ui.status("job", "ready")
      end)
    ''');

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', 'hi']);

    expect(code, 0);
    expect(out, 'Done.\n');
    expect(err, 'den: job: busy\nden: job: ready\n');
  });

  test('a read tool call logs tool_call and tool_result with the file content', () async {
    final h = Harness.create(context: false)
      ..file('notes.txt', 'line 1\nline 2\nline 3\n')
      ..script([
        {
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'notes.txt', 'offset': 2, 'limit': 1},
            },
          ],
        },
        {'text': 'The second line is line 2.'},
      ]);

    final (code, out, _) = await h.cli(['--provider', 'echo', '-p', 'what is on line 2?']);

    expect(code, 0);
    expect(out, 'The second line is line 2.\n');
    final types = h.entries.map((e) => e['type']).toList();
    expect(types, ['session_start', 'user', 'assistant', 'tool_call', 'tool_result', 'assistant']);
    final call = h.entries[3]['data'] as Map;
    expect(call['name'], 'read');
    expect(call['id'], 'c1');
    final result = h.entries[4]['data'] as Map;
    expect(result['id'], 'c1');
    expect(result['is_error'], false);
    expect(result['content'], 'line 2\n[lines 2-2 of 3; use offset 3 to continue]');
  });

  test('den -p --meter prints the final meter to stderr after the answer', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'Hello.',
          'usage': {'input': 1200, 'output': 34},
        },
      ]);

    final (code, out, err) = await h.cli(['--provider', 'echo', '--meter', '-p', 'hi']);

    expect(code, 0);
    expect(out, 'Hello.\n');
    expect(err, 'meter: 1234 / 200000 tokens\n');
  });

  test('--tools limits what the model gets and what runs; --session-dir keeps the session apart', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
            {
              'id': 'b1',
              'name': 'bash',
              'input': {'command': 'echo no'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final seen = h.extension('seen', '''
      den.provider({ name = "seen", context_window = 1000, stream = function(request, emit)
        local names = {}
        for i, tool in ipairs(request.tools) do names[i] = tool.name end
        emit({ type = "text", text = table.concat(names, ",") .. " " .. request.level })
      end })
    ''');
    final apart = '${h.dataDir}/sessions/agents';
    final args = ['--tools', 'read, edit', '--level', 'low', '--session-dir', apart];
    expect((await h.cli([...args, '-e', seen, '--provider', 'seen', '-p', 'x'])).$2, 'edit,read low\n');
    expect(Directory(apart).listSync().where((f) => f.path.endsWith('.jsonl')), hasLength(1));
    // Nobody continues the session of a subagent.
    final (code, _, err) = await h.cli(['--provider', 'echo', '--continue', '-p', 'x']);
    expect(code, 1);
    expect(err, contains('no session to continue'));
    expect((await h.cli(['--provider', 'echo', '--session-dir', apart, '--continue', '-p', 'x'])).$1, 0);

    final core = await Core.start(
      CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'echo', tools: {'read'}, env: h.env),
    );
    addTearDown(core.close);
    await prompt(core, 'go');
    final [read, bash] = h.entries.where((e) => e['type'] == 'tool_result').map((e) => e['data'] as Map).toList();
    expect(read['content'], contains('alpha'));
    expect(bash['content'], 'unknown tool "bash"');
  });
}

void commandTests() {
  test('den -p "/name args" runs a registered command and prints its result', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension(
      'cmd',
      'den.command("greet", function(args) return "hello " .. args end, { argument = { name = "who", description = "Whom to greet" } })',
    );

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', '/greet world']);

    expect(err, isEmpty);
    expect(code, 0);
    expect(out, 'hello world\n');
  });

  test('den -p runs a command whose text starts on the next line', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension(
      'cmd',
      'den.command("say", function(text) return "said " .. text end, { argument = { name = "text", description = "What" } })',
    );
    expect(await h.cli(['--provider', 'echo', '-e', ext, '-p', '/say\nhello\nyou']), (0, 'said hello\nyou\n', ''));
  });

  test('den -p "/unknown" goes to the model as a prompt', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Model answer.'},
      ]);

    final (code, out, _) = await h.cli(['--provider', 'echo', '-p', '/nope x']);

    expect(code, 0);
    expect(out, 'Model answer.\n');
  });

  test('den -p exits 0 when only a handler failed, and still reports it', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('faulty', 'den.on("before_turn", function() error("bad") end)');

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', 'hi']);

    expect((code, out), (0, 'Hi.\n'));
    expect(err, contains('faulty: before_turn handler failed'));
  });

  test('den -p exits 1 when the turn fails, or a core command', () async {
    final h = Harness.create()..script([]);

    expect((await h.cli(['--provider', 'echo', '-p', 'hi'])).$1, 1);
    expect((await h.cli(['--provider', 'echo', '-p', '/compact'])).$1, 1);
    expect((await h.cli(['--provider', 'echo', '-p', '/name'])).$1, 1);
  });

  test('den -p with a failing command exits 1 and reports the error', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension('cmd', 'den.command("boom", function() error("bad") end)');

    final (code, _, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', '/boom']);

    expect(code, 1);
    expect(err, contains('/boom'));
  });
}
