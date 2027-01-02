import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../lua/ffi.dart' show den_own_session;
import '../lua/host.dart';
import 'confine.dart';

/// Processes that extensions start with `den.proc.spawn`. Output arrives as
/// events that Lua takes one at a time with `read`: `{stream = "stdout" |
/// "stderr", data}`, then one `{exit, killed, timed_out}`, which every later
/// `read` repeats. stdin stays writable while output streams.
class Processes {
  /// [env] is the environment of every process; [dotenv] adds the variables that it does not set.
  /// From now on no child can take the terminal from den.
  Processes(Map<String, String> env, Map<String, String> dotenv) : _env = _childEnvironment(env, dotenv) {
    den_own_session(1);
  }
  final Map<String, String> _env;

  /// Also those that ended: an extension can read their last output and their exit later.
  final _procs = <int, _Proc>{};
  var _next = 0;

  /// Ids of the processes started while a turn runs; a cancel kills them.
  Set<int>? turn;

  /// The running [turn], unless the caller works outside of it (see [outsideTurn]).
  Set<int>? get turnOfCaller => Zone.current[#outsideTurn] == true ? null : turn;

  /// Runs [work] beside the turns: a process that it starts belongs to none, whichever turn runs then.
  static T outsideTurn<T>(T Function() work) => runZoned(work, zoneValues: {#outsideTurn: true});

  /// Runs the turn [work]. It can start in the zone of [outsideTurn], when a `stop` handler sent the prompt.
  static T insideTurn<T>(T Function() work) => runZoned(work, zoneValues: {#outsideTurn: false});

  /// The [turn] of the last [cancel].
  Set<int>? _cancelled;

  /// The process `args.id` when [owner] started it; that of another extension counts as missing.
  _Proc _find(Object owner, Map<String, Object?> args) {
    final proc = _procs[args['id']];
    if (proc == null || proc.owner != owner) throw HostError('den.proc: no process ${args['id']}');
    return proc;
  }

  /// The full path of [cmd] on the PATH that processes get, or null.
  String? pathOf(String cmd) => which(cmd, _env, windows: Platform.isWindows);

  Future<Map<String, Object?>> read(Object owner, Map<String, Object?> args) => _find(owner, args).read();

  Future<void> write(Object owner, Map<String, Object?> args) {
    final proc = _find(owner, args);
    final data = args['data'];
    if (data is! String) throw HostError('den.proc: write needs a string');
    return proc.write(data);
  }

  Future<void> closeStdin(Object owner, Map<String, Object?> args) async {
    await _find(owner, args).closeStdin();
  }

  /// Kills the process `args.id` of [owner].
  Future<void> killOne(Object owner, Map<String, Object?> args) => _find(owner, args).kill();

  Future<Map<String, Object?>> wait(Object owner, Map<String, Object?> args) => _find(owner, args).done.future;

  /// Kills the processes of the running turn; one that is still starting dies as soon as it runs.
  Future<void> cancel() => kill(_cancelled = turn ?? {});

  /// Kills the processes that [owner] started.
  Future<void> killOf(Object owner) => kill([
    for (final MapEntry(key: id, value: proc) in _procs.entries)
      if (proc.owner == owner) id,
  ]);

  /// Kills the processes in [ids], or all processes, with their children.
  Future<void> kill([Iterable<int>? ids]) =>
      Future.wait([for (final id in (ids ?? _procs.keys).toList()) ?_procs[id]?.kill()]);

  /// The processes that the system starts now. They have no id yet, so [kill] does not know them.
  final _starting = <Future<void>>{};
  var _closed = false;

  /// Kills all processes, also those that are still starting. No other one can start from now on.
  Future<void> close() async {
    _closed = true;
    await Future.wait(_starting.toList());
    await kill();
  }

  /// Starts a process for [owner]. A relative directory starts at [cwd].
  Future<Map<String, Object?>> spawn(Object owner, Map<String, Object?> args, String cwd) {
    if (_closed) throw HostError('den.proc.spawn: den closes');
    final started = _spawn(owner, args, cwd);
    final done = started.then<void>((_) {}, onError: (_) {});
    _starting.add(done);
    done.whenComplete(() => _starting.remove(done));
    return started;
  }

  /// Runs [cmd] for den itself, not for an extension, and returns its exit code and its stdout. Null when it cannot start
  /// or does not end within [timeout]: a part of the output must not pass for all of it. A cancel of the turn does not
  /// stop it.
  Future<({int exitCode, String stdout})?> output(
    String cmd,
    List<String> args, {
    required String cwd,
    required Duration timeout,
  }) async {
    final owner = Object();
    final out = StringBuffer();
    try {
      final started = await spawn(owner, {
        'cmd': cmd,
        'args': args,
        'timeout': timeout.inMilliseconds,
        'background': true,
      }, cwd);
      while (true) {
        final event = await read(owner, {'id': started['id']});
        if (event['stream'] == 'stdout') out.write(event['data']);
        if (event['exit'] case final int code) {
          return event['killed'] == true ? null : (exitCode: code, stdout: '$out');
        }
      }
    } on HostError {
      return null;
    }
  }

  Future<Map<String, Object?>> _spawn(Object owner, Map<String, Object?> args, String cwd) async {
    final cmd = args['cmd'];
    if (cmd is! String || cmd.isEmpty) throw HostError('den.proc.spawn: cmd is required');
    final argv = [for (final a in args['args'] as List? ?? const []) '$a'];
    final dir = args['cwd'] is String ? resolvePath(args['cwd'] as String, cwd) : cwd;
    final env = _override(_env, args['env']);
    final timeout = args['timeout'];
    // The turn can end, and the next one start, while the process starts.
    final owningTurn = args['background'] == true ? null : turnOfCaller;
    final Process process;
    try {
      process = await Process.start(
        // Windows itself searches its system directory before PATH, where
        // `bash.exe` is WSL, so den searches PATH first.
        Platform.isWindows ? which(cmd, env, windows: true) ?? cmd : cmd,
        argv,
        workingDirectory: dir,
        environment: env,
        includeParentEnvironment: false,
      );
    } on ProcessException catch (e) {
      throw HostError('den.proc.spawn: cannot start $cmd: ${e.message}');
    }
    final id = ++_next;
    final proc = _procs[id] = _Proc(
      owner,
      process,
      lines: args['lines'] == true,
      timeout: timeout is num ? Duration(milliseconds: timeout.toInt()) : null,
    );
    owningTurn?.add(id);
    if (owningTurn != null && identical(owningTurn, _cancelled)) unawaited(proc.kill());
    return {'id': id, 'pid': process.pid};
  }
}

/// The variable with the terminal's secret for resume reports (OSC 7577).
const resumeTokenVariable = 'OSC7577_TOKEN';

/// Variables without which a program does not start or cannot work.
const _vital = ['PATH', 'PATHEXT', 'SYSTEMROOT', 'COMSPEC', 'TEMP', 'TMP'];

/// What processes get: [env] over [dotenv]. An embedder or a test can give a few variables
/// only, so [_vital] ones that are missing come from den's own environment.
/// Children never get [resumeTokenVariable]: with it, a command the model runs
/// could register any command to start after a terminal restart.
Map<String, String> _childEnvironment(Map<String, String> env, Map<String, String> dotenv) {
  // Windows compares names without case.
  final names = {for (final name in env.keys) Platform.isWindows ? name.toUpperCase() : name};
  return {
    ...dotenv,
    for (final name in _vital)
      if (!names.contains(name)) name: ?Platform.environment[name],
    ...env,
  }..remove(resumeTokenVariable);
}

/// [base] with [overrides] applied; a null value (`den.json.null` in Lua) removes a variable.
Map<String, String> _override(Map<String, String> base, Object? overrides) {
  final env = {...base};
  if (overrides is! Map) return env;
  for (final MapEntry(:key, :value) in overrides.entries) {
    // Windows compares names without case.
    if (Platform.isWindows) env.removeWhere((k, _) => k.toUpperCase() == '$key'.toUpperCase());
    env.remove(key);
    if (value != null) env['$key'] = '$value';
  }
  return env;
}

/// The full path of [cmd] on PATH (with PATHEXT on Windows), or null.
String? which(String cmd, Map<String, String> env, {required bool windows}) {
  if (cmd.contains(RegExp(r'[\\/]'))) return File(cmd).existsSync() ? cmd : null;
  // Windows compares names without case.
  String? get(String name) => env.entries.where((e) => e.key.toUpperCase() == name).firstOrNull?.value;
  var exts = windows ? (get('PATHEXT') ?? '.COM;.EXE;.BAT;.CMD').split(';') : [''];
  // `claude.exe` has its extension already.
  if (exts.any((e) => e.isNotEmpty && cmd.toUpperCase().endsWith(e.toUpperCase()))) exts = ['', ...exts];
  for (final dir in (get('PATH') ?? '').split(windows ? ';' : ':').where((d) => d.isNotEmpty)) {
    for (final ext in exts) {
      final path = '$dir${Platform.pathSeparator}$cmd$ext';
      if (File(path).existsSync()) return path;
    }
  }
  return null;
}

/// Time the output pipes may stay open after the process exited (a background
/// child can hold them). Output after that is dropped.
const _drainGrace = Duration(milliseconds: 500);

class _Proc {
  final Object owner;

  /// Null once the extension read the exit: nothing is left to do with the process then.
  Process? _process;
  var _events = Queue<Map<String, Object?>>();
  final done = Completer<Map<String, Object?>>();
  Completer<void>? _wake;
  Timer? _timer;
  var _killed = false;
  var _timedOut = false;

  _Proc(this.owner, Process process, {required bool lines, Duration? timeout}) : _process = process {
    // A write to a process that exited fails asynchronously; write() reports it.
    process.stdin.done.catchError((_) {});
    if (timeout != null) {
      _timer = Timer(timeout, () {
        _timedOut = true;
        kill();
      });
    }
    final out = _pipe('stdout', process.stdout, lines);
    final err = _pipe('stderr', process.stderr, lines);
    process.exitCode.then((code) async {
      _timer?.cancel();
      await Future.wait([out, err]).timeout(_drainGrace, onTimeout: () => []);
      final exit = {'exit': code, 'killed': _killed, 'timed_out': _timedOut};
      _push(exit);
      done.complete(exit);
    });
  }

  Future<void> _pipe(String name, Stream<List<int>> bytes, bool lines) {
    final closed = Completer<void>();
    var text = bytes.transform(const Utf8Decoder(allowMalformed: true));
    if (lines) text = text.transform(const LineSplitter());
    text.listen((data) => _push({'stream': name, 'data': data}), onDone: closed.complete);
    return closed.future;
  }

  void _push(Map<String, Object?> event) {
    if (done.isCompleted) return;
    _events.add(event);
    _wake?.complete();
    _wake = null;
  }

  /// The next event; waits for one.
  Future<Map<String, Object?>> read() async {
    if (_events.isEmpty) {
      if (done.isCompleted) return done.future;
      await (_wake ??= Completer<void>()).future;
    }
    final event = _events.removeFirst();
    // An extension can start thousands of processes until the next reload. Of this one, only [done] stays.
    if (event.containsKey('exit')) {
      _process = null;
      _events = Queue();
    }
    return event;
  }

  /// The last write. Each one waits for the one before: stdin refuses data during a flush.
  Future<void> _written = Future.value();

  Future<void> write(String data) {
    final write = _written.then((_) => _write(data));
    _written = write.catchError((_) {});
    return write;
  }

  /// Closes stdin after the writes that still wait.
  Future<void> closeStdin() => _written.then((_) => _process?.stdin.close()).catchError((_) {});

  Future<void> _write(String data) async {
    final stdin = _process?.stdin;
    if (stdin == null) throw HostError('den.proc: cannot write to stdin: the process ended');
    try {
      stdin.add(utf8.encode(data));
      await stdin.flush();
    } catch (e) {
      throw HostError('den.proc: cannot write to stdin: $e');
    }
  }

  Future<void> kill() async {
    final process = _process;
    if (process == null || done.isCompleted) return;
    _killed = true;
    await _killTree(process.pid);
    await done.future;
  }
}

/// Kills [pid] and all its descendants.
///
/// A process can start another one after `ps` ran. So each process found is
/// stopped first, and `ps` runs again until it shows no new one: a stopped
/// process starts nothing. The rounds are limited, in case the tree grows
/// faster than `ps` reads it.
Future<void> _killTree(int pid) async {
  if (Platform.isWindows) {
    await _runOfSystem('taskkill', ['/F', '/T', '/PID', '$pid']);
    return;
  }
  final tree = {pid};
  try {
    Process.killPid(pid, ProcessSignal.sigstop);
    for (var round = 0; round < 10; round++) {
      final found = _descendants(pid, await _childrenByParent()).difference(tree);
      if (found.isEmpty) break;
      for (final p in found) {
        Process.killPid(p, ProcessSignal.sigstop);
      }
      tree.addAll(found);
    }
  } finally {
    for (final p in tree) {
      Process.killPid(p, ProcessSignal.sigkill);
    }
  }
}

/// Runs a program of the system that ends by itself, in the environment of den without [resumeTokenVariable].
Future<ProcessResult> _runOfSystem(String cmd, List<String> args) => Process.run(
  cmd,
  args,
  environment: {...Platform.environment}..remove(resumeTokenVariable),
  includeParentEnvironment: false,
);

Future<Map<int, List<int>>> _childrenByParent() async {
  final children = <int, List<int>>{};
  final ps = await _runOfSystem('ps', ['-A', '-o', 'pid=,ppid=']);
  for (final line in '${ps.stdout}'.split('\n')) {
    final fields = line.trim().split(RegExp(r'\s+')).map(int.tryParse).toList();
    if (fields.length == 2 && fields[0] != null && fields[1] != null) {
      children.putIfAbsent(fields[1]!, () => []).add(fields[0]!);
    }
  }
  return children;
}

Set<int> _descendants(int pid, Map<int, List<int>> children) {
  final found = <int>{};
  final open = [pid];
  while (open.isNotEmpty) {
    for (final child in children[open.removeLast()] ?? const <int>[]) {
      if (found.add(child)) open.add(child);
    }
  }
  return found;
}
