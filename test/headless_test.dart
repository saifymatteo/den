import 'package:test/test.dart';

import 'hindsight_test.dart' show hindsightHome, selfHosted;
import 'support/fake_http.dart';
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
    final server = await FakeHttp.start();
    final h = Harness.create()
      ..script([
        {'text': 'Done.'},
      ]);
    h.vars.addAll(hindsightHome(h, selfHosted(server, {'autoInject': 'recall'})));
    h.enableOptional();

    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);

    expect(code, 0);
    expect(out, 'Done.\n');
    expect(err, contains('den: hindsight: ● Hindsight · recall failed: HTTP 404'));
    expect(err, isNot(contains('hindsight: hindsight:')));
  });

  test('a read tool call logs tool_call and tool_result with the file content', () async {
    final h = Harness.create()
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
}

void commandTests() {
  test('den -p "/name args" runs a registered command and prints its result', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension('cmd', 'den.command("greet", function(args) return "hello " .. args end)');

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', '/greet world']);

    expect(err, isEmpty);
    expect(code, 0);
    expect(out, 'hello world\n');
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
