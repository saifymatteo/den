import 'dart:convert';

/// An answer that says why a request failed. The codes are those of JSON-RPC and ACP.
class RpcError implements Exception {
  const RpcError(this.code, this.message, {this.data});
  const RpcError.invalidRequest(String message) : this(-32600, message);
  const RpcError.unknownMethod(String method) : this(-32601, 'den does not know the method "$method"');
  const RpcError.invalidParams(String message) : this(-32602, message);
  const RpcError.internal(String message) : this(-32603, message);
  RpcError.unknownSession(String id) : this(-32002, 'no open session "$id"', data: {'sessionId': id});

  final int code;
  final String message;
  final Object? data;

  Map<String, Object?> toJson() => {'code': code, 'message': message, 'data': ?data};
}

/// Answers a request with its result. Of a notification, nobody reads the result.
typedef RpcHandler = Future<Map<String, Object?>> Function(String method, Map<String, Object?> params);

/// JSON-RPC 2.0 with one message on each line.
class Rpc {
  Rpc(this._out, this._handle);

  final StringSink _out;
  final RpcHandler _handle;

  void notify(String method, Map<String, Object?> params) => _send({'method': method, 'params': params});

  /// Handles one line of the other side. A line that is no message gets an error, and the next one works again.
  Future<void> receive(String line) async {
    if (line.trim().isEmpty) return;
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException catch (e) {
      return _fail(null, RpcError(-32700, 'the line is not JSON: ${e.message}'));
    }
    if (message is! Map<String, Object?>) {
      return _fail(null, const RpcError.invalidRequest('a message must be a JSON object'));
    }
    final isRequest = message.containsKey('id');
    final id = message['id'];
    final method = message['method'];
    final params = message['params'] ?? const <String, Object?>{};
    // den sends no requests, so an answer belongs to nothing.
    if (method == null && (message.containsKey('result') || message.containsKey('error'))) return;
    try {
      if (method is! String) throw const RpcError.invalidRequest('"method" must be a string');
      if (params is! Map<String, Object?>) throw const RpcError.invalidParams('"params" must be an object');
      final result = await _handle(method, params);
      if (isRequest) _send({'id': id, 'result': result});
    } on RpcError catch (e) {
      if (isRequest || method is! String) _fail(id, e);
    } catch (e) {
      if (isRequest) _fail(id, RpcError.internal('$e'));
    }
  }

  void _fail(Object? id, RpcError error) => _send({'id': id, 'error': error.toJson()});

  void _send(Map<String, Object?> message) => _out.writeln(jsonEncode({'jsonrpc': '2.0', ...message}));
}
