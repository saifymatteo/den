import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/core.dart';
import '../signals.dart';
import 'chat.dart';
import 'rpc.dart';

/// The version of ACP that den speaks.
const _protocolVersion = 1;

/// The ACP agent: an editor drives den over [input] and [out] (ADR 0042). [out] gets only messages of ACP, and [err]
/// the warnings. [startCore] starts the core of a chat in a directory. Returns the exit code when the editor ends.
Future<int> serveAcp({
  required Stream<List<int>> input,
  required StringSink out,
  required StringSink err,
  required String version,
  required Future<Core> Function(String cwd) startCore,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watchSignal,
}) async {
  final ended = Completer<void>();
  void end() {
    if (!ended.isCompleted) ended.complete();
  }

  final signals = onEndSignal((_) => end(), interrupt: true, watch: watchSignal);
  final server = _Server(out, err, version, startCore);
  stdout.done.ignore(); // The same error as in the zone.
  // A write to an editor that crashed fails in the zone that wrote, where nobody can catch it, and would end den before
  // its processes.
  final outer = Zone.current;
  final lines = runZonedGuarded(
    () => input
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(server.receive, onDone: end, onError: (_) => end()),
    (error, stack) {
      // Only stdout and stderr have no path.
      if (error case FileSystemException(path: '')) return end();
      outer.handleUncaughtError(error, stack);
    },
  );
  await ended.future;
  // The signals stay caught until the end: a second one must not end den before its processes.
  await server.close();
  await lines?.cancel();
  for (final signal in signals) {
    await signal.cancel();
  }
  return 0;
}

class _Server {
  _Server(StringSink out, this._err, this._version, this._startCore) {
    _rpc = Rpc(out, _handle);
  }

  final StringSink _err;
  final String _version;
  final Future<Core> Function(String cwd) _startCore;
  late final Rpc _rpc;

  /// The open chats by the id of their session.
  final _chats = <String, Chat>{};

  /// The chats that start.
  final _starting = <Future<void>>{};
  var _initialized = false;

  void receive(String line) => unawaited(_rpc.receive(line));

  Future<void> close() async {
    await Future.wait(List.of(_starting));
    await Future.wait([for (final chat in _chats.values) chat.close()]);
  }

  Future<Map<String, Object?>> _handle(String method, Map<String, Object?> params) async {
    if (!_initialized && method != 'initialize') {
      throw const RpcError.invalidRequest('the first request must be "initialize"');
    }
    switch (method) {
      case 'initialize':
        _initialized = true;
        return {
          'protocolVersion': _protocolVersion,
          'agentCapabilities': {
            'sessionCapabilities': {'close': <String, Object?>{}},
          },
          'agentInfo': {'name': 'den', 'title': 'den', 'version': _version},
          'authMethods': <Object?>[],
        };
      case 'session/new':
        final start = _open(_directory(params));
        final done = start.then<void>((_) {}, onError: (_) {});
        _starting.add(done);
        unawaited(done.whenComplete(() => _starting.remove(done)));
        return {'sessionId': await start};
      case 'session/prompt':
        final chat = _chat(params);
        return {'stopReason': await chat.prompt(_text(params['prompt']))};
      case 'session/cancel':
        _chat(params).cancel();
        return const {};
      case 'session/close':
        await _chats.remove(_string(params, 'sessionId'))?.close();
        return const {};
      default:
        throw RpcError.unknownMethod(method);
    }
  }

  /// Opens a chat and returns the id of its session.
  Future<String> _open(String cwd) async {
    final Core core;
    try {
      core = await _startCore(cwd);
    } on StateError catch (e) {
      throw RpcError.internal(e.message);
    }
    for (final warning in core.info['warnings']! as List<Object?>) {
      _warn('$warning');
    }
    late final Chat chat;
    chat = Chat(
      core,
      update: (update) => _rpc.notify('session/update', {'sessionId': chat.id, 'update': update}),
      warn: _warn,
    );
    _chats[chat.id] = chat;
    return chat.id;
  }

  void _warn(String message) => _err.writeln('den: $message');

  Chat _chat(Map<String, Object?> params) {
    final id = _string(params, 'sessionId');
    return _chats[id] ?? (throw RpcError.unknownSession(id));
  }
}

String _string(Map<String, Object?> params, String name) => switch (params[name]) {
  final String value => value,
  _ => throw RpcError.invalidParams('"$name" must be a string'),
};

/// The working directory of a new chat.
String _directory(Map<String, Object?> params) {
  final cwd = _string(params, 'cwd');
  if (!Directory(cwd).isAbsolute) throw RpcError.invalidParams('"cwd" must be an absolute path, not "$cwd"');
  if (!Directory(cwd).existsSync()) throw RpcError.invalidParams('the folder "$cwd" does not exist');
  return cwd;
}

/// The text of the content blocks of a prompt. ACP asks each agent for texts and links.
String _text(Object? blocks) {
  if (blocks is! List || blocks.isEmpty) throw const RpcError.invalidParams('"prompt" must be a list of content');
  return [
    for (final block in blocks)
      switch (block) {
        {'type': 'text', 'text': final String text} => text,
        {'type': 'resource_link', 'uri': final String uri} => _path(uri),
        {'type': final type} => throw RpcError.invalidParams('den cannot read content of the type "$type"'),
        _ => throw const RpcError.invalidParams('a part of "prompt" has no "type"'),
      },
  ].join('\n\n');
}

/// The path of a link to a file, or the link itself.
String _path(String link) {
  final uri = Uri.tryParse(link);
  if (uri == null || !uri.isScheme('file')) return link;
  try {
    return uri.toFilePath();
  } on UnsupportedError {
    return link;
  }
}
