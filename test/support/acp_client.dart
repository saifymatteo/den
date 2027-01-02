import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'acp_schema.dart';
import 'harness.dart';

/// An error that den answered.
class AcpError implements Exception {
  AcpError(this.code, this.message, this.data);

  final int code;
  final String message;
  final Object? data;

  @override
  String toString() => 'AcpError $code: $message';
}

/// An editor that drives `den acp`, over the same bytes as a real one. Each line of den must be a message of ACP that
/// fits the published schema.
class AcpClient {
  AcpClient._(this._input);

  final StreamSink<List<int>> _input;
  final _waiting = <Object, (String, Completer<Map<String, Object?>>)>{};
  final _updates = StreamController<(String, Map<String, Object?>)>.broadcast();
  var _nextId = 0;

  /// The lines of a den of [spawn].
  StreamSubscription<String>? _output;

  /// The answers without an id, such as to a line that is no JSON.
  final strays = <Map<String, Object?>>[];

  /// The updates so far of all chats, each with the id of its session.
  final updates = <(String, Map<String, Object?>)>[];

  /// The ids of the chats that [open] opened.
  final chats = <String>[];

  /// What den wrote to stderr.
  final errors = StringBuffer();

  /// The exit code of den.
  late final Future<int> exitCode;

  /// Starts `den acp` in this process, with the provider `echo` unless [args] name another one.
  static AcpClient start(Harness h, {List<String> args = const ['--provider', 'echo']}) {
    final input = StreamController<List<int>>();
    final client = AcpClient._(input.sink);
    client.exitCode = runCli(
      ['--data-dir', h.dataDir, ...args, 'acp'],
      env: h.env,
      input: input.stream,
      out: _Lines(client.receive),
      err: client.errors,
    );
    addTearDown(client.end);
    return client;
  }

  /// Starts `den acp` and makes the first request, as each editor does.
  static Future<AcpClient> ready(Harness h, {List<String> args = const ['--provider', 'echo']}) async {
    final client = start(h, args: args);
    await client.initialize();
    return client;
  }

  /// Starts `den acp` as a process of its own.
  static Future<(AcpClient, Process)> spawn(Harness h, {List<String> args = const []}) async {
    final process = await Process.start(Platform.resolvedExecutable, [
      'test/support/den_process.dart',
      ...['--data-dir', h.dataDir, '--provider', 'echo', ...args, 'acp'],
    ], environment: h.env);
    final client = AcpClient._(process.stdin);
    final started = Completer<int>();
    client._output = process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      if (started.isCompleted) return client.receive(line);
      // What comes before this line is from `dart` and from the program of the test.
      if (line.startsWith('pid ')) started.complete(int.parse(line.substring(4)));
    });
    process.stderr.transform(utf8.decoder).listen(client.errors.write);
    client.exitCode = process.exitCode;
    addTearDown(() {
      process.kill(ProcessSignal.sigkill);
      return process.exitCode;
    });
    await started.future;
    return (client, process);
  }

  Future<Map<String, Object?>> initialize() => request('initialize', {
    'protocolVersion': 1,
    'clientCapabilities': <String, Object?>{},
    'clientInfo': {'name': 'test', 'version': '1.0.0'},
  });

  /// Opens a chat in [cwd] and returns the id of its session.
  Future<String> open(String cwd) async {
    final answer = await request('session/new', {'cwd': cwd, 'mcpServers': <Object?>[]});
    final id = answer['sessionId']! as String;
    chats.add(id);
    return id;
  }

  /// Sends [text] to the chat [session] and returns why the turn stopped.
  Future<Object?> prompt(String session, String text) async => (await request('session/prompt', {
    'sessionId': session,
    'prompt': [
      {'type': 'text', 'text': text},
    ],
  }))['stopReason'];

  Future<Map<String, Object?>> request(String method, Object? params) {
    final id = _nextId++;
    final answer = Completer<Map<String, Object?>>();
    _waiting[id] = (method, answer);
    sendLine(jsonEncode({'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params}));
    return answer.future;
  }

  void notify(String method, Object? params) =>
      sendLine(jsonEncode({'jsonrpc': '2.0', 'method': method, 'params': params}));

  void sendLine(String line) => _input.add(utf8.encode('$line\n'));

  /// The next update of the kind [kind], in any chat.
  Future<Map<String, Object?>> nextUpdate(String kind) async =>
      (await _updates.stream.firstWhere((u) => u.$2['sessionUpdate'] == kind)).$2;

  /// The updates of the chat [session] of the kind [kind].
  List<Map<String, Object?>> updatesOf(String session, String kind) => [
    for (final (id, update) in updates)
      if (id == session && update['sessionUpdate'] == kind) update,
  ];

  /// The texts of the chunks of the kind [kind] in the chat [session].
  List<Object?> chunks(String session, String kind) => [
    for (final update in updatesOf(session, kind)) (update['content']! as Map)['text'],
  ];

  /// Closes the pipes in both directions, as an editor that crashes. Only for a den of [spawn].
  Future<void> crash() async {
    await _output!.cancel();
    await _input.close();
  }

  /// Closes stdin, as an editor that ends, and returns the exit code of den.
  Future<int> end() async {
    await _input.close();
    return exitCode;
  }

  void receive(String line) {
    final message = jsonDecode(line) as Map<String, Object?>;
    expect(message['jsonrpc'], '2.0', reason: line);
    if (message['method'] case final String method) {
      expect(acpProblem(method, message['params']), isNull, reason: line);
      final params = message['params']! as Map<String, Object?>;
      final update = (params['sessionId']! as String, params['update']! as Map<String, Object?>);
      updates.add(update);
      _updates.add(update);
      return;
    }
    final error = message['error'] as Map?;
    final waiting = _waiting.remove(message['id']);
    if (waiting == null) return strays.add(message);
    final (method, answer) = waiting;
    if (error != null) {
      return answer.completeError(AcpError(error['code'] as int, error['message'] as String, error['data']));
    }
    expect(acpProblem(method, message['result'], isResult: true), isNull, reason: line);
    answer.complete(message['result']! as Map<String, Object?>);
  }
}

/// Gives each whole line that is written to it to [_line].
class _Lines implements StringSink {
  _Lines(this._line);

  final void Function(String line) _line;
  final _rest = StringBuffer();

  @override
  void write(Object? object) {
    final lines = '$_rest$object'.split('\n');
    _rest
      ..clear()
      ..write(lines.removeLast());
    lines.forEach(_line);
  }

  @override
  void writeln([Object? object = '']) => write('$object\n');

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) => write(objects.join(separator));

  @override
  void writeCharCode(int charCode) => write(String.fromCharCode(charCode));
}
