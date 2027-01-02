import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../lua/host.dart';
import 'images.dart';

const _defaultTimeout = Duration(seconds: 30);

/// Serves `den.http`: `{method, url, headers, body, timeout}` to `{status, body}`.
/// A non-string body goes as JSON. Any status is a result; a network failure or
/// the timeout (ms, whole request) raises [HostError].
Future<Map<String, Object?>> httpRequest(Map<String, Object?> args) async {
  final (url, method, headers, body, timeout) = (
    args['url'],
    args['method'] ?? 'GET',
    args['headers'] ?? const {},
    args['body'],
    args['timeout'],
  );
  if (url is! String) throw HostError('den.http: url must be a string');
  if (method is! String) throw HostError('den.http: method must be a string');
  if (headers is! Map) throw HostError('den.http: headers must be a table');
  if (timeout != null && timeout is! num) throw HostError('den.http: timeout must be a number of ms');
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
    throw HostError('den.http: not an http(s) url: $url');
  }
  final limit = timeout is num ? Duration(milliseconds: timeout.toInt()) : _defaultTimeout;

  final client = HttpClient();
  Future<Map<String, Object?>> send() async {
    final request = await client.openUrl(method.toUpperCase(), uri);
    headers.forEach((name, value) => request.headers.set('$name', '$value'));
    if (body != null) {
      if (body is! String) request.headers.contentType ??= ContentType.json;
      request.add(utf8.encode(body is String ? body : jsonEncode(body)));
    }
    final response = await request.close();
    return {'status': response.statusCode, 'body': await utf8.decodeStream(response)};
  }

  try {
    return await send().timeout(limit);
  } on TimeoutException {
    throw HostError('den.http: $method $url timed out after ${limit.inMilliseconds} ms');
  } on IOException catch (e) {
    throw HostError('den.http: $method $url: $e');
  } finally {
    client.close(force: true);
  }
}

/// Streaming `den.http.open` requests and `den.http.serve` loopback servers.
/// Generic: it knows nothing of what the extension relays.
class HttpStreams {
  HttpStreams(this._images);
  final ImageStore _images;

  final _responses = <int, _Open>{};
  final _servers = <int, _Server>{};
  final _conns = <int, _Conn>{};
  var _next = 0;

  /// Ids of the client requests and server connections started during a turn;
  /// a cancel closes them.
  Set<int>? turn;

  /// The next chunk of the response `args.id`; null at its end.
  Future<Object?> read(Object owner, Map<String, Object?> args) async => _find(_responses, owner, args).read();

  /// Aborts the request `args.id`, if it is still open.
  void close(Object owner, Map<String, Object?> args) => _mine(_responses, owner, args)?.abort();

  Future<void> closeServer(Object owner, Map<String, Object?> args) async {
    if (_mine(_servers, owner, args) != null) await _servers.remove(args['id'])?.close();
  }

  /// [respond], [write] and [finish] answer the request `args.id` to a server of [owner].
  Future<void> respond(Object owner, Map<String, Object?> args) async => _find(_conns, owner, args).respond(args);

  Future<void> write(Object owner, Map<String, Object?> args) async {
    final text = args['text'];
    if (text is! String) throw HostError('den.http: write needs a string');
    await _find(_conns, owner, args).write(text);
  }

  Future<void> finish(Object owner, Map<String, Object?> args) async => _find(_conns, owner, args).finish();

  /// Closes the client requests and server connections of the running turn.
  Future<void> cancel() async {
    final ids = turn?.toList() ?? const <int>[];
    for (final id in ids) {
      _responses[id]?.abort(cancelled: true);
      _conns[id]?.destroy();
    }
  }

  /// Closes every request, connection and server, or only those of [owner].
  Future<void> closeAll([Object? owner]) async {
    bool closes(_Owned handle) => owner == null || handle.owner == owner;
    for (final r in _responses.values.where(closes).toList()) {
      r.abort();
    }
    await Future.wait([for (final s in _servers.values.where(closes).toList()) s.close()]);
  }

  /// The handle `args.id` when [owner] opened it; another extension's handle
  /// counts as missing.
  T? _mine<T extends _Owned>(Map<int, T> from, Object owner, Map<String, Object?> args) {
    final found = from[args['id']];
    return found != null && found.owner == owner ? found : null;
  }

  T _find<T extends _Owned>(Map<int, T> from, Object owner, Map<String, Object?> args) =>
      _mine(from, owner, args) ?? (throw HostError('den.http: no open ${args['id']}'));

  /// Serves `den.http.open`.
  Future<Map<String, Object?>> open(Object owner, Map<String, Object?> args) async {
    final (url, method, headers, body, timeout, idle) = (
      args['url'],
      args['method'] ?? 'GET',
      args['headers'] ?? const {},
      args['body'],
      args['timeout'],
      args['idle_timeout'],
    );
    if (url is! String) throw HostError('den.http: url must be a string');
    if (method is! String) throw HostError('den.http: method must be a string');
    if (headers is! Map) throw HostError('den.http: headers must be a table');
    if (timeout != null && timeout is! num) throw HostError('den.http: timeout must be a number of ms');
    if (idle != null && idle is! num) throw HostError('den.http: idle_timeout must be a number of ms');
    if (timeout != null && idle != null) throw HostError('den.http: use timeout or idle_timeout, not both');
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      throw HostError('den.http: not an http(s) url: $url');
    }
    final given = idle ?? timeout;
    final limit = given is num ? Duration(milliseconds: given.toInt()) : _defaultTimeout;
    final what = 'den.http: $method $url';
    final id = ++_next;
    final open = _Open(owner, what, limit, isIdle: idle != null);
    _responses[id] = open;
    turn?.add(id);
    try {
      final request = await open.client.openUrl(method.toUpperCase(), uri);
      headers.forEach((name, value) => request.headers.set('$name', '$value'));
      if (body != null) {
        if (body is! String) request.headers.contentType ??= ContentType.json;
        request.add(utf8.encode(_images.fill(body is String ? body : jsonEncode(body))));
      }
      final response = await request.close();
      open.start(response);
      final out = <String, Object?>{};
      response.headers.forEach((name, values) => out[name] = values.join(', '));
      return {'id': id, 'status': response.statusCode, 'headers': out};
    } on TimeoutException {
      _responses.remove(id);
      throw HostError('$what timed out after ${limit.inMilliseconds} ms');
    } on IOException catch (e) {
      _responses.remove(id);
      throw HostError(open.timedOut ? '$what timed out after ${limit.inMilliseconds} ms' : '$what: $e');
    } catch (_) {
      _responses.remove(id);
      rethrow;
    }
  }

  /// Serves `den.http.serve`.
  Future<Map<String, Object?>> serve(LuaExtension ext, Map<String, Object?> args) async {
    final handler = args['handler'];
    if (handler is! int) throw HostError('den.http.serve: handler must be a function');
    final random = Random.secure();
    final prefix = base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]).replaceAll('=', '');
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final id = ++_next;
    final server = _Server(ext, http);
    _servers[id] = server;
    http.listen((request) async {
      final path = request.uri.path;
      final inside = path == '/$prefix' || path.startsWith('/$prefix/');
      if (!inside || request.headers.value('origin') != null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close().catchError((_) {});
        return;
      }
      final body = await request
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .join()
          .catchError((_) => '');
      final connId = ++_next;
      final conn = _Conn(ext, request.response);
      _conns[connId] = conn;
      server.conns.add(conn);
      turn?.add(connId);
      final headers = <String, Object?>{};
      request.headers.forEach((name, values) => headers[name] = values.join(', '));
      final rest = path.substring(prefix.length + 1);
      Future<void> end() async {
        if (!conn.responded) conn.response.statusCode = HttpStatus.internalServerError;
        await conn.finish();
        _conns.remove(connId);
        server.conns.remove(conn);
      }

      ext
          .call(handler, [
            {
              'id': connId,
              'method': request.method,
              'path': rest.isEmpty ? '/' : rest,
              'query': request.uri.query,
              'headers': headers,
              'body': body,
            },
          ])
          .then<void>((_) => end(), onError: (Object _) => end())
          .catchError((_) {});
    });
    return {'id': id, 'url': 'http://127.0.0.1:${http.port}/$prefix'};
  }
}

/// A handle that belongs to the extension that opened it.
abstract class _Owned {
  Object get owner;
}

class _Open implements _Owned {
  @override
  final Object owner;
  final String what;
  final Duration limit;

  /// Whether [limit] counts only the time without data, and not the whole request.
  final bool isIdle;
  final client = HttpClient();
  StreamIterator<String>? _chunks;
  Timer? _timer;
  var timedOut = false;
  var _aborted = false;
  var _cancelled = false;

  _Open(this.owner, this.what, this.limit, {required this.isIdle}) {
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer(limit, () {
      timedOut = true;
      abort();
    });
  }

  void start(HttpClientResponse response) {
    if (isIdle) _timer?.cancel();
    _chunks = StreamIterator(response.cast<List<int>>().transform(const Utf8Decoder(allowMalformed: true)));
  }

  Future<String?> read() async {
    final chunks = _chunks;
    if (chunks == null || _aborted && !timedOut && !_cancelled) return null;
    try {
      // The time in which the extension works on a chunk does not count.
      if (isIdle && !_aborted) _startTimer();
      while (await chunks.moveNext()) {
        if (isIdle) _startTimer();
        if (chunks.current.isEmpty) continue;
        if (isIdle) _timer?.cancel();
        return chunks.current;
      }
    } catch (e) {
      if (timedOut) throw HostError('$what timed out after ${limit.inMilliseconds} ms');
      if (_cancelled) throw HostError('$what: cancelled');
      if (_aborted) return null;
      throw HostError('$what: $e');
    }
    if (timedOut) throw HostError('$what timed out after ${limit.inMilliseconds} ms');
    if (_cancelled) throw HostError('$what: cancelled');
    _timer?.cancel();
    client.close();
    return null;
  }

  void abort({bool cancelled = false}) {
    if (cancelled) _cancelled = true;
    if (_aborted) return;
    _aborted = true;
    _timer?.cancel();
    client.close(force: true);
  }
}

class _Conn implements _Owned {
  @override
  final Object owner;
  final HttpResponse response;
  Socket? _socket;
  var responded = false;
  var _finished = false;
  var disconnected = false;

  _Conn(this.owner, this.response);

  /// Sends the head. The core detaches the socket and writes chunked HTTP itself:
  /// dart:io neither sends the head before the first body bytes nor notices a
  /// client that went away.
  Future<void> respond(Map<String, Object?> args) async {
    if (responded) throw HostError('den.http: respond was already called');
    responded = true;
    final status = args['status'];
    final code = status is num ? status.toInt() : 200;
    final head = StringBuffer('HTTP/1.1 $code ${_reason(code)}\r\n');
    final headers = args['headers'];
    if (headers is Map) {
      headers.forEach((name, value) {
        final line = '$name: $value';
        if (line.contains('\r') || line.contains('\n') || '$name'.isEmpty) {
          throw HostError('den.http: bad header $name');
        }
        final lower = '$name'.toLowerCase();
        if (lower == 'transfer-encoding' || lower == 'content-length' || lower == 'connection') return;
        head.write('$line\r\n');
      });
    }
    head.write('transfer-encoding: chunked\r\nconnection: close\r\n\r\n');
    final socket = await response.detachSocket(writeHeaders: false);
    _socket = socket;
    socket.done.then<void>((_) {}, onError: (_) {}).whenComplete(() => disconnected = true);
    // Input that ends means the client closed.
    socket.listen((_) {}, onDone: () => disconnected = true, onError: (_) => disconnected = true, cancelOnError: true);
    socket.add(utf8.encode('$head'));
    await socket.flush().catchError((_) {});
  }

  Future<void> write(String text) async {
    final socket = _socket;
    if (socket == null) throw HostError('den.http: write before respond');
    if (_finished) throw HostError('den.http: the response is finished');
    if (disconnected) throw HostError('den.http: the client disconnected');
    if (text.isEmpty) return;
    final bytes = utf8.encode(text);
    try {
      socket
        ..add(utf8.encode('${bytes.length.toRadixString(16)}\r\n'))
        ..add(bytes)
        ..add(const [13, 10]);
      await socket.flush();
    } catch (e) {
      disconnected = true;
      throw HostError('den.http: the client disconnected');
    }
    if (disconnected) throw HostError('den.http: the client disconnected');
  }

  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    final socket = _socket;
    if (socket == null) {
      await response.close().catchError((_) {});
      return;
    }
    try {
      if (!disconnected) socket.add(utf8.encode('0\r\n\r\n'));
      await socket.flush();
    } catch (_) {}
    socket.destroy();
  }

  void destroy() {
    _finished = true;
    disconnected = true;
    final socket = _socket;
    if (socket != null) {
      socket.destroy();
    } else {
      response.detachSocket(writeHeaders: false).then((s) => s.destroy(), onError: (_) {});
    }
  }
}

const _reasons = {
  200: 'OK',
  201: 'Created',
  204: 'No Content',
  400: 'Bad Request',
  401: 'Unauthorized',
  403: 'Forbidden',
  404: 'Not Found',
  429: 'Too Many Requests',
  500: 'Internal Server Error',
  502: 'Bad Gateway',
  529: 'Overloaded',
};

String _reason(int code) => _reasons[code] ?? 'Status';

class _Server implements _Owned {
  @override
  final Object owner;
  final HttpServer http;
  final conns = <_Conn>{};
  var _closed = false;
  _Server(this.owner, this.http);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final c in conns.toList()) {
      c.destroy();
    }
    await http.close(force: true);
  }
}
