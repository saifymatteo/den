import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'resume_command_test.dart' show command;
import 'support/harness.dart';

/// The logs of the subagents in the data dir of [h].
List<File> _logs(Harness h) => [
  for (final file in Directory('${h.dataDir}/sessions/agents').listSync().whereType<File>())
    if (file.path.endsWith('.jsonl')) file,
];

String _idOf(File log) => log.uri.pathSegments.last.replaceFirst('.jsonl', '');

List<Map<String, Object?>> _entries(File log) => [
  for (final line in log.readAsLinesSync()) jsonDecode(line) as Map<String, Object?>,
];

/// Starts a subagent as a process of its own. It is in its turn when this returns, and stays there until the file `go` is
/// in the working directory. [pid] is the id of den itself.
Future<({Process process, int pid, File log})> _running(Harness h) async {
  final waits = h.extension(
    'waits',
    '''
    den.provider({ name = "waits", context_window = 1000, stream = function(_, emit)
      den.ui.status("turn", "runs")
      while not pcall(den.fs.read, den.cwd() .. "/go") do den.sleep(20) end
      emit({ type = "text", text = "Went." })
    end })
  ''',
    capabilities: ['fs'],
  );
  final process = await Process.start(Platform.resolvedExecutable, [
    'test/support/den_process.dart',
    ...['--data-dir', h.dataDir, '--cwd', h.workDir, '-e', waits],
    ...['--provider', 'waits', '--parent', 'p1', '-p', 'look'],
  ], environment: h.env);
  addTearDown(() {
    process.kill(ProcessSignal.sigkill);
    return process.exitCode;
  });
  final id = Completer<int>();
  process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    if (line.startsWith('pid ')) id.complete(int.parse(line.substring(4)));
  });
  final errors = StringBuffer();
  final runs = Completer<void>();
  process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    errors.writeln(line);
    if (line == 'den: turn: runs') runs.complete();
  });
  await Future.any([runs.future, process.exitCode.then((code) => throw StateError('den ended with $code: $errors'))]);
  return (process: process, pid: await id.future, log: _logs(h).single);
}

void main() {
  test('--parent records the session that started it, apart from the sessions of the user', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Found it.'},
      ]);

    final (code, out, err) = await h.cli(['--provider', 'echo', '--parent', 'p1', '-p', 'look']);

    expect((code, out), (0, 'Found it.\n'), reason: err);
    final log = _logs(h).single;
    expect(_entries(log).first, containsPair('data', containsPair('subagent_of', 'p1')));
    expect(Directory('${h.dataDir}/sessions').listSync().whereType<File>(), isEmpty);
    final (continued, _, why) = await h.cli(['--provider', 'echo', '--continue', '-p', 'x']);
    expect(continued, 1);
    expect(why, contains('no session to continue'));
    final (chosen, _, unknown) = await h.cli(['-p', 'x']);
    expect(chosen, 1, reason: 'the last model is not that of a subagent');
    expect(unknown, contains('no provider selected'));
  });

  test('--parent is only for a new headless run', () async {
    final h = Harness.create();
    for (final args in [
      ['--parent', 'p1'],
      ['--parent', 'p1', '-p', 'x', '--continue'],
      ['--parent', 'p1', '-p', 'x', '--resume', 'old'],
    ]) {
      final (code, _, err) = await h.cli(args);
      expect(code, 64, reason: '$args');
      expect(err, contains('--parent'));
    }
  });

  test('--resume with the id of a subagent goes on in its log, with all tools', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {'text': 'Found it.'},
        {
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Read it.'},
      ]);
    await h.cli(['--provider', 'echo', '--parent', 'p1', '--tools', 'bash', '-p', 'look']);
    final log = _logs(h).single;

    final (code, out, err) = await h.cli(['--resume', _idOf(log), '-p', 'read it']);

    expect((code, out), (0, 'Read it.\n'), reason: err);
    final result = _entries(log).singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], contains('alpha'));
    expect(_logs(h), hasLength(1));
  });

  // To start den from its source takes some seconds.
  group('a subagent that runs in another process', timeout: const Timeout(Duration(minutes: 3)), () {
    test('can be read, but not continued; after its end it can', () async {
      final h = Harness.create();
      final agent = await _running(h);
      final core = await h.core();
      final own = core.log.sessionId;
      final before = agent.log.readAsStringSync();

      final refused = core.messages.firstWhere((m) => m['type'] == 'error');
      await command(core, 'resume', _idOf(agent.log));
      expect((await refused)['message'], contains('still runs'));
      expect(core.log.sessionId, own);
      for (final session in [_idOf(agent.log), agent.log.path]) {
        final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', session, '-p', 'x']);
        expect(code, 1);
        expect(err, contains('still runs'));
      }
      expect(before, contains('"text":"look"'));
      expect(agent.log.readAsStringSync(), before, reason: 'nobody wrote into it');

      h.file('go', '');
      expect(await agent.process.exitCode, 0);
      await command(core, 'resume', _idOf(agent.log));
      expect(core.log.sessionId, _idOf(agent.log));
      expect(agent.log.parent.listSync(), hasLength(1), reason: 'the lock is gone');
    });

    test('can be continued after it was killed', () async {
      final h = Harness.create();
      final agent = await _running(h);
      expect(Process.killPid(agent.pid, ProcessSignal.sigkill), isTrue);
      await agent.process.exitCode;

      final core = await h.core();
      await command(core, 'resume', _idOf(agent.log));

      expect(core.log.sessionId, _idOf(agent.log));
      expect(agent.log.parent.listSync(), hasLength(1), reason: 'den removes the lock that stayed');
    });
  });
}
