import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Runs the tool [name] of the extra extensions [exts] and returns its tool_result data.
Future<Map> runTool(Harness h, List<String> exts, String name) async {
  h.script([
    {
      'tool_calls': [
        {'id': 't1', 'name': name, 'input': <String, Object?>{}},
      ],
    },
    {'text': 'Done.'},
  ]);
  final core = await h.core(extensions: exts);
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': 'go'});
  await done;
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

void main() {
  hostErrors();
  test('a kill reaches the children that a process starts meanwhile', () async {
    final h = Harness.create();
    // A sleep time that no other process has marks the children.
    final marker = '98${DateTime.now().microsecondsSinceEpoch % 10000000}';
    h.file(
      'fork.sh',
      r'echo up; i=0; while [ $i -lt 400 ]; do sleep $marker & i=$((i+1)); done; wait'.replaceFirst(r'$marker', marker),
    );
    addTearDown(() => Process.run('pkill', ['-9', '-f', 'sleep $marker']));
    final ext = h.extension(
      'fork',
      '''
      den.tool({ name = "fork", run = function()
        local p = den.proc.spawn({ cmd = "sh", args = { "fork.sh" } })
        p:read()
        p:kill()
        return "killed"
      end })
    ''',
      capabilities: ['proc'],
    );

    expect((await runTool(h, [ext], 'fork'))['content'], 'killed');

    Future<bool> running() async =>
        '${(await Process.run('ps', ['-A', '-o', 'args='])).stdout}'.contains('sleep $marker');
    // The system needs a moment to end killed processes; one that escaped stays.
    for (var i = 0; i < 50 && await running(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(await running(), isFalse);
  }, testOn: '!windows');

  test('den.proc keeps stdin writable while stdout streams line by line', () async {
    final h = Harness.create();
    // A conversation: each answer is read before the next line is written.
    // The child is a Dart script, so the test runs the same on every platform.
    h.file('chat.dart', r'''
      import 'dart:io';
      void main() {
        for (String? l; (l = stdin.readLineSync()) != null;) {
          print('got $l');
        }
        print('bye');
      }
    ''');
    final ext = h.extension(
      'chat',
      '''
      den.tool({ name = "chat", run = function()
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "chat.dart" }, lines = true })
        local seen = {}
        for _, word in ipairs({ "one", "two" }) do
          p:write(word .. "\\n")
          seen[#seen + 1] = p:read().data
        end
        p:close_stdin()
        seen[#seen + 1] = p:read().data
        seen[#seen + 1] = "exit " .. p:read().exit
        return table.concat(seen, "|")
      end })
    ''',
      capabilities: ['proc'],
    );

    final result = await runTool(h, [ext], 'chat');

    expect(result, {'id': 't1', 'content': 'got one|got two|bye|exit 0', 'is_error': false});
  });

  test('den.proc without the proc capability is a Lua error', () async {
    final h = Harness.create();
    final ext = h.extension('sneaky', '''
      den.tool({ name = "sneaky", run = function() den.proc.spawn({ cmd = "den-no-such-program" }) end })
    ''');

    final result = await runTool(h, [ext], 'sneaky');

    expect(result['is_error'], true);
    expect(result['content'], contains('proc.spawn needs the "proc" capability'));
  });

  test('den.proc.spawn of a missing program is a Lua error', () async {
    final h = Harness.create();
    final ext = h.extension(
      'missing',
      '''
      den.tool({ name = "missing", run = function() den.proc.spawn({ cmd = "den-no-such-program" }) end })
    ''',
      capabilities: ['proc'],
    );

    final result = await runTool(h, [ext], 'missing');

    expect(result['is_error'], true);
    expect(result['content'], contains('cannot start den-no-such-program'));
  });
}

void hostErrors() {
  test('a host call that throws a non-HostError is a Lua error', () async {
    final h = Harness.create();
    final ext = h.extension(
      'bad',
      '''
      den.tool({ name = "bad", run = function() den.proc.spawn({ cmd = "x", args = {} }) end })
    ''',
      capabilities: ['proc'],
    );

    final result = await runTool(h, [ext], 'bad');

    expect(result['is_error'], true);
    expect(result['content'], contains('proc.spawn'));
  });

  test('a host call at load time is an error, not an abort', () async {
    final h = Harness.create();
    h.script([
      {'text': 'x'},
    ]);
    final ext = h.extension('early', 'den.proc.spawn({ cmd = "x", args = {} })', capabilities: ['proc']);

    final (code, _, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', 'hi']);

    expect(code, isNot(0));
    expect(err, contains('early:1: proc.spawn'));
  });
}
