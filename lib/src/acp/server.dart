import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/core.dart';
import '../signals.dart';
import 'chat.dart';
import 'rpc.dart';

/// The version of ACP that den speaks.
const _protocolVersion = 1;

/// How long a new chat waits for the models of all providers. The models of a slower one join the list later.
const _modelsTimeout = Duration(seconds: 2);

/// Starts the core of a chat in the directory [cwd]. [onMessage] gets each of its messages, from the start on.
typedef StartCore = Future<Core> Function(String cwd, {void Function(Map<String, Object?> message)? onMessage});

/// The ACP agent: an editor drives den over [input] and [out] (ADR 0042). [out] gets only messages of ACP, and [err]
/// the warnings. Returns the exit code when the editor ends.
Future<int> serveAcp({
  required Stream<List<int>> input,
  required StringSink out,
  required StringSink err,
  required String version,
  required String dataDir,
  required StartCore startCore,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watchSignal,
}) async {
  final ended = Completer<void>();
  void end() {
    if (!ended.isCompleted) ended.complete();
  }

  final signals = onEndSignal((_) => end(), interrupt: true, watch: watchSignal);
  final server = _Server(out, err, version, dataDir, startCore);
  final lines = survivingClosedOutput(
    () => input
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(server.receive, onDone: end, onError: (_) => end()),
    onGone: end,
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
  _Server(StringSink out, this._err, this._version, this._dataDir, this._startCore) {
    _rpc = Rpc(out, _handle);
  }

  final StringSink _err;
  final String _version;
  final String _dataDir;
  final StartCore _startCore;
  late final Rpc _rpc;

  /// The open chats by the id of their session.
  final _chats = <String, Chat>{};

  /// The chats that open now, and those that close.
  final _opening = <Future<void>>{};
  final _closing = <Future<void>>{};
  var _initialized = false;

  void receive(String line) => unawaited(_rpc.receive(line));

  /// Closes all chats. An extension that hangs at the start of its chat must not keep den open.
  Future<void> close() async {
    await Future.wait(_opening).timeout(terminateTimeout, onTimeout: () => const []);
    for (final id in List.of(_chats.keys)) {
      unawaited(_close(id));
    }
    await Future.wait(_closing);
  }

  Future<void> _close(String id) async {
    final chat = _chats.remove(id);
    if (chat != null) await _during(_closing, chat.close());
  }

  /// Keeps [work] in [running] until it ends.
  Future<T> _during<T>(Set<Future<void>> running, Future<T> work) {
    final ended = work.then<void>((_) {}, onError: (_) {});
    running.add(ended);
    unawaited(ended.whenComplete(() => running.remove(ended)));
    return work;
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
        final chat = await _during(_opening, _open(_directory(params)));
        return {'sessionId': chat.id, 'configOptions': chat.options};
      case 'session/prompt':
        final chat = _chat(params);
        return {'stopReason': await chat.prompt(_text(params['prompt']))};
      case 'session/set_config_option':
        final chat = _chat(params)..setOption(_string(params, 'configId'), params['value']);
        return {'configOptions': chat.options};
      case 'session/cancel':
        _chat(params).cancel();
        return const {};
      case 'session/close':
        await _close(_string(params, 'sessionId'));
        return const {};
      default:
        throw RpcError.unknownMethod(method);
    }
  }

  /// Opens a chat.
  Future<Chat> _open(String cwd) async {
    late final Chat chat;
    chat = Chat(
      cwd,
      _dataDir,
      update: (update) => _rpc.notify('session/update', {'sessionId': chat.id, 'update': update}),
      warn: _warn,
    );
    final Core core;
    try {
      core = chat.core = await _startCore(cwd, onMessage: chat.received);
    } on StateError catch (e) {
      throw RpcError.internal(e.message);
    }
    final asked = core.messages.firstWhere((m) => m['type'] == 'session');
    core.send({'type': 'session'});
    final session = await asked;
    chat.id = session['id']! as String;
    for (final warning in session['warnings']! as List<Object?>) {
      _warn('warning: $warning');
    }
    // An editor sets the model that it remembers only when the first list has it.
    final listed = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
    core.send({'type': 'models'});
    await Future.any([listed, Future<void>.delayed(_modelsTimeout)]);
    _chats[chat.id] = chat;
    // The editor knows the chat only after the answer, so the updates come after it.
    Timer.run(chat.start);
    return chat;
  }

  void _warn(String message) => _err.writeln('den: $message');

  Chat _chat(Map<String, Object?> params) {
    final id = _string(params, 'sessionId');
    final chat = _chats[id] ?? (throw RpcError.unknownSession(id));
    // The editor that names the chat knows it. A request can come before the timer of [_open].
    return chat..start();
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
