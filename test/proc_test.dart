import 'dart:convert';
import 'dart:io';

import 'package:den/src/core/proc.dart' show Processes, resumeTokenVariable, which;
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

  test('tasks that write to one process at the same time all reach it, and a close waits for them', () async {
    final h = Harness.create();
    h.file('count.dart', r'''
      import 'dart:io';
      void main() {
        var bytes = 0;
        for (String? l; (l = stdin.readLineSync()) != null;) bytes += l!.length;
        print(bytes);
      }
    ''');
    final ext = h.extension(
      'writers',
      '''
      den.tool({ name = "writers", run = function()
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "count.dart" }, lines = true })
        local problems = {}
        for i = 1, 8 do
          den.task(function()
            local ok, problem = pcall(p.write, p, ("x"):rep(100000) .. "\\n")
            if not ok then problems[#problems + 1] = problem end
          end)
        end
        den.sleep(1)
        p:close_stdin()
        return p:read().data .. table.concat(problems)
      end })
    ''',
      capabilities: ['proc'],
    );

    expect((await runTool(h, [ext], 'writers'))['content'], '800000');
  });

  test('a process that still starts when den closes does not stay behind', () async {
    final h = Harness.create();
    final marker = '97${DateTime.now().microsecondsSinceEpoch % 10000000}';
    addTearDown(() => Process.run('pkill', ['-9', '-f', 'sleep $marker']));
    final ext = h.extension(
      'late-start',
      '''
      den.on("session_start", function()
        for i = 1, 20 do den.task(function() den.proc.spawn({ cmd = "sleep", args = { "$marker" } }) end) end
      end)
    ''',
      capabilities: ['proc'],
    );

    final core = await h.core(extensions: [ext]);
    await core.close();

    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect('${(await Process.run('ps', ['-A', '-o', 'args='])).stdout}', isNot(contains('sleep $marker')));
  }, testOn: '!windows');

  group('a program that den runs for itself', () {
    /// Runs the shell [script] as den runs `lsof`, in an environment with the token.
    Future<({int exitCode, String stdout})?> run(Processes procs, String script, {int seconds = 20}) => procs.output(
      'sh',
      ['-c', script],
      cwd: Directory.systemTemp.path,
      timeout: Duration(seconds: seconds),
    );
    Processes processes() => Processes({...Platform.environment, resumeTokenVariable: 'secret'}, const {});
    Future<bool> runs(String text) async => '${(await Process.run('ps', ['-A', '-o', 'args='])).stdout}'.contains(text);

    test('gives its output and its exit code, and never gets the token of the terminal', () async {
      final answer = await run(processes(), 'echo "token:\$$resumeTokenVariable"; exit 1');
      expect(answer, (exitCode: 1, stdout: 'token:\n'));
    });

    test('is killed at the timeout, and a part of its output does not count', () async {
      final marker = 'sleep 96${DateTime.now().microsecondsSinceEpoch % 10000000}';
      expect(await run(processes(), 'echo part; $marker; echo end', seconds: 1), isNull);
      expect(await runs(marker), isFalse);
    });

    test('is killed when den closes, and no other one starts', () async {
      final marker = 'sleep 95${DateTime.now().microsecondsSinceEpoch % 10000000}';
      final procs = processes();
      final answer = run(procs, 'echo part; $marker; echo end');
      while (!await runs(marker)) {}
      await procs.close();
      expect(await answer, isNull);
      expect(await runs(marker), isFalse);
      expect(await run(procs, 'echo late'), isNull);
    });
  }, testOn: '!windows');

  test('the ps of a kill does not get the token of the terminal', () async {
    final h = Harness.create();
    final seen = '${h.root.path}/seen';
    final real = which('ps', Platform.environment, windows: false);
    final fake = File('${h.root.path}/bin/ps')..createSync(recursive: true);
    fake.writeAsStringSync('#!/bin/sh\necho "token:\$$resumeTokenVariable" >> "$seen"\nexec $real "\$@"\n');
    Process.runSync('chmod', ['700', fake.path]);
    h.script([
      {'text': 'Done.'},
    ]);
    final ext = h.extension(
      'kills',
      'den.on("session_start", function() den.proc.spawn({ cmd = "sleep", args = { "60" } }):kill() end)',
      capabilities: ['proc'],
    );
    final result = await Process.run(
      Platform.resolvedExecutable,
      ['run', 'bin/den.dart', '--data-dir', h.dataDir, '--cwd', h.workDir, '-e', ext, '--provider', 'echo', '-p', 'hi'],
      environment: {
        ...h.env,
        'PATH': '${fake.parent.path}:${Platform.environment['PATH']}',
        resumeTokenVariable: 'secret',
      },
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(File(seen).readAsLinesSync().toSet(), {'token:'});
  }, testOn: '!windows');

  test('a process that ended keeps its output and its exit for the extension', () async {
    final h = Harness.create();
    h.file('short.dart', "void main() => print('last words');");
    final ext = h.extension(
      'late',
      '''
      den.tool({ name = "late", run = function()
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "short.dart" }, lines = true })
        p:wait()
        den.sleep(50)
        p:close_stdin()
        p:kill()
        local words = p:read().data
        local first = p:read().exit
        -- den keeps only the exit from here on.
        local _, problem = pcall(p.write, p, "late")
        p:close_stdin()
        p:kill()
        return table.concat({ words, first, p:read().exit, p:wait().exit, problem:match("cannot write .*") }, " ")
      end })
    ''',
      capabilities: ['proc'],
    );

    expect((await runTool(h, [ext], 'late'))['content'], 'last words 0 0 0 cannot write to stdin: the process ended');
  });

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

  test('a process gets the environment that den.env reads, and no other', () async {
    final h = Harness.create();
    h.vars['FROM_CORE'] = 'yes';
    h.file('env.dart', r'''
      import 'dart:io';
      void main() {
        final env = Platform.environment;
        print('${env['FROM_CORE']} ${env['HOME'] ?? env['USERPROFILE']}');
      }
    ''');
    final ext = h.extension(
      'env',
      '''
      den.tool({ name = "env", run = function()
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "env.dart" }, lines = true })
        return p:read().data
      end })
    ''',
      capabilities: ['proc'],
    );

    expect((await runTool(h, [ext], 'env'))['content'], 'yes null');
  });

  test('which finds a Windows program with and without its extension', () {
    final dir = Directory.systemTemp.createTempSync('den_which_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final exe = '${dir.path}${Platform.pathSeparator}tool.exe';
    File(exe).writeAsStringSync('');
    File('${dir.path}${Platform.pathSeparator}notes.txt').writeAsStringSync('');
    final env = {'Path': dir.path, 'PATHEXT': '.com;.exe'};

    expect(which('tool', env, windows: true), exe);
    expect(which('tool.exe', env, windows: true), exe);
    expect(which('notes.txt', env, windows: true), isNull);
  });

  test('den.proc.which searches the PATH that a process gets', () async {
    final h = Harness.create();
    h.vars['PATH'] = h.workDir;
    final name = Platform.isWindows ? 'den-tool.exe' : 'den-tool';
    h.file(name, '');
    final ext = h.extension(
      'which',
      '''
      den.tool({ name = "which", run = function() return den.proc.which("$name") end })
    ''',
      capabilities: ['proc'],
    );

    expect((await runTool(h, [ext], 'which'))['content'], '${h.workDir}${Platform.pathSeparator}$name');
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

  test('a process leads its own group, so it cannot take the terminal of den', () async {
    final h = Harness.create();
    final ext = h.extension(
      'group',
      '''
      den.tool({ name = "group", run = function()
        return (den.proc.spawn({ cmd = "sh", args = { "-c", "echo \$\$; ps -o pgid= -p \$\$" } }):collect())
      end })
    ''',
      capabilities: ['proc'],
    );

    final result = await runTool(h, [ext], 'group');

    final [pid, group] = '${result['content']}'.trim().split(RegExp(r'\s+'));
    expect(group, pid);
  }, testOn: '!windows');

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

    expect(code, 0, reason: 'den starts without it');
    expect(err, contains('extension "early" is not loaded: early:1: proc.spawn'));
  });
}
