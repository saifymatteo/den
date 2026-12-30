import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// One answer of [FakeUpstream]: the SSE stream of a recorded `claude -p`
/// fixture (its `stream_event` lines), or [body] with [status].
class UpstreamReply {
  final String? fixture;
  final int status;
  final String? body;

  /// Ends the connection before `message_stop`.
  final bool cut;

  /// Stops after the first text and leaves the connection open.
  final bool stall;

  const UpstreamReply({this.fixture, this.status = 200, this.body, this.cut = false, this.stall = false});
}

/// A request the fake upstream received.
typedef UpstreamRequest = ({String method, String path, Map<String, String> headers, List<int> body});

/// A fake Messages API on loopback. Request N gets reply N; it records every request.
class FakeUpstream {
  final HttpServer _server;
  final List<UpstreamReply> replies;
  final received = <UpstreamRequest>[];

  FakeUpstream._(this._server, this.replies);

  static Future<FakeUpstream> start(List<UpstreamReply> replies) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeUpstream._(server, replies);
    server.listen(fake._serve);
    addTearDown(() => server.close(force: true));
    return fake;
  }

  String get url => 'http://127.0.0.1:${_server.port}';

  /// A loopback URL where nothing listens.
  static Future<String> refused() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close(force: true);
    return 'http://127.0.0.1:$port';
  }

  Future<void> _serve(HttpRequest request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(', '));
    final body = [for (final chunk in await request.toList()) ...chunk];
    final n = received.length;
    received.add((method: request.method, path: request.uri.toString(), headers: headers, body: body));
    final reply = n < replies.length ? replies[n] : const UpstreamReply(status: 500, body: 'no reply left');
    final response = request.response..statusCode = reply.status;
    try {
      final fixture = reply.fixture;
      if (fixture == null) {
        response
          ..headers.contentType = ContentType.json
          ..write(reply.body ?? '');
        await response.close();
        return;
      }
      final events = [
        for (final line in File(fixture).readAsLinesSync())
          if ((jsonDecode(line) as Map)['type'] == 'stream_event') (jsonDecode(line) as Map)['event'] as Map,
      ];
      final frames = [for (final e in events) 'event: ${e['type']}\ndata: ${jsonEncode(e)}\n\n'];
      response.headers.contentType = ContentType('text', 'event-stream');
      if (reply.cut) {
        frames.removeLast();
        response.contentLength = frames.join().length + 1000;
      }
      if (reply.stall) response.bufferOutput = false; // Else dart:io keeps the text until the end.
      for (final frame in frames) {
        response.write(frame);
        await response.flush();
        if (reply.stall && frame.contains('text_delta')) return;
      }
      await response.close();
    } on Object {
      // The cut ends the response with an error on purpose.
    }
  }
}
