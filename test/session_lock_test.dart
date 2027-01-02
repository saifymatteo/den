import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'resume_command_test.dart' show command;
import 'support/harness.dart';

/// Starts a den of its own on [h] with [args]. It is in its turn when this returns, and stays there.
Future<({Process process, int pid})> _otherDen(Harness h, List<String> args) async {
  final waits = h.extension('waits', '''
    den.provider({ name = "waits", context_window = 1000, stream = function()
      den.ui.status("turn", "runs")
      while true do den.sleep(20) end
    end })
  ''');
  final process = await Process.start(Platform.resolvedExecutable, [
    'test/support/den_process.dart',
    ...['--data-dir', h.dataDir, '--cwd', h.workDir, '-e', waits, '--provider', 'waits'],
    ...args,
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
  return (process: process, pid: await id.future);
}

void main() {
  test('a session that is open cannot be opened again, by its id or its path', () async {
    final h = Harness.create();
    final first = await h.core();
    final log = first.log.file;
    final before = log.readAsStringSync();

    for (final session in [first.log.sessionId, log.path]) {
      final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', session, '-p', 'x']);
      expect(code, 1);
      expect(err, allOf(contains(first.log.sessionId), contains('already open'), contains('close it there')));
    }
    expect(log.readAsStringSync(), before, reason: 'nobody wrote into it');
  });

  test('/resume refuses a session that is open, and stays where it is', () async {
    final h = Harness.create();
    final first = await h.core();
    final second = await h.core();
    final own = second.log.sessionId;

    final refused = second.messages.firstWhere((m) => m['type'] == 'error');
    await command(second, 'resume', first.log.sessionId);

    expect((await refused)['message'], contains('already open'));
    expect(second.log.sessionId, own);
  });

  test('/resume of the own session goes on in it', () async {
    final h = Harness.create();
    final core = await h.core();
    final own = core.log.sessionId;

    await command(core, 'resume', own);
    await command(core, 'resume', core.log.file.path);
    await command(core, 'name', 'still here');

    expect(core.log.sessionId, own);
    expect(h.entries.last['data'], {'name': 'still here'});
    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', own, '-p', 'x']);
    expect(code, 1);
    expect(err, contains('already open'));
  });

  test('a start that fails frees the session', () async {
    final h = Harness.create();
    final core = await h.core();
    final file = core.log.file;
    await core.close();
    final good = file.readAsStringSync();
    file.writeAsStringSync('$good{"id":"bad","type":"model","parent":"${core.log.leaf}","data":"no object"}\n');

    await expectLater(h.core(resume: file.path), throwsA(anything));

    file.writeAsStringSync(good);
    final again = await h.core(resume: file.path);
    expect(again.log.sessionId, core.log.sessionId);
  });

  test('the error for a subagent that runs a follow-up says so', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Found it.'},
      ]);
    await h.cli(['--provider', 'echo', '--parent', 'p1', '-p', 'look']);
    final log = Directory('${h.dataDir}/sessions/agents').listSync().whereType<File>().single;
    await h.core(resume: log.path);

    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', log.path, '-p', 'x']);

    expect(code, 1);
    expect(err, allOf(contains('subagent'), contains('still runs')));
  });

  test('a session is free after /new, /fork, /resume and the exit, and stays locked over /reload', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Ok.'},
      ]);
    final core = await h.core();
    Future<bool> isFree(String id) async {
      final other = await h.core();
      await command(other, 'resume', id);
      final opened = other.log.sessionId == id;
      await other.close();
      return opened;
    }

    final first = core.log.sessionId;
    final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'hi'});
    await end;
    await command(core, 'reload', '');
    expect(await isFree(first), isFalse);

    await command(core, 'fork', '');
    final fork = core.log.sessionId;
    expect(fork, isNot(first));
    expect((await isFree(first), await isFree(fork)), (true, false));

    await command(core, 'new', '');
    final fresh = core.log.sessionId;
    expect((await isFree(fork), await isFree(fresh)), (true, false));

    await command(core, 'resume', first);
    expect((await isFree(fresh), await isFree(first)), (true, false));

    await core.close();
    expect(await isFree(first), isTrue);
  });

  // To start den from its source takes some seconds.
  group('with a den in another process', timeout: const Timeout(Duration(minutes: 3)), () {
    test('--continue names the session that is open and opens no other one', () async {
      final h = Harness.create();
      await _otherDen(h, ['-p', 'look']);
      final log = h.logFile;
      final before = log.readAsStringSync();

      final (code, _, err) = await h.cli(['--provider', 'echo', '--continue', '-p', 'x']);

      expect(code, 1);
      expect(err, contains('already open'));
      expect(log.readAsStringSync(), before);
      expect(h.logFile.path, log.path, reason: 'no new session');
    });

    test('a den that resumed a session locks it, and a killed one leaves it free', () async {
      final h = Harness.create();
      final old = await h.core();
      final id = old.log.sessionId;
      await old.close();
      final other = await _otherDen(h, ['--resume', id, '-p', 'look']);
      final core = await h.core();

      final refused = core.messages.firstWhere((m) => m['type'] == 'error');
      await command(core, 'resume', id);
      expect((await refused)['message'], contains('already open'));

      expect(Process.killPid(other.pid, ProcessSignal.sigkill), isTrue);
      await other.process.exitCode;
      await command(core, 'resume', id);
      expect(core.log.sessionId, id);
    });
  });
}
