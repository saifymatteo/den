import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'fake_openai.dart';

export 'fake_openai.dart' show ChatReply, OpenAIRequest, providersFile, testKey;

/// A fake Anthropic Messages API on loopback. `GET /v1/models` answers
/// [models]; request N to `POST /v1/messages` gets reply N of [replies]: an
/// SSE stream of its chunks (each one named event), or its error body.
/// It records every request.
class FakeAnthropic {
  final HttpServer _server;
  final List<ChatReply> replies;
  final Object? models;
  final received = <OpenAIRequest>[];

  FakeAnthropic._(this._server, this.replies, this.models);

  static Future<FakeAnthropic> start(List<ChatReply> replies, {Object? models}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeAnthropic._(server, replies, models);
    server.listen(fake._serve);
    addTearDown(() => server.close(force: true));
    return fake;
  }

  /// The `baseUrl` of a providers.json entry, as pi writes it (no `/v1`).
  String get url => 'http://127.0.0.1:${_server.port}';

  /// The message requests, in order.
  List<OpenAIRequest> get calls => [
    for (final r in received)
      if (r.path == '/v1/messages') r,
  ];

  Future<void> _serve(HttpRequest request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(', '));
    final text = await utf8.decodeStream(request);
    received.add((
      method: request.method,
      path: request.uri.path,
      headers: headers,
      body: text.isEmpty ? null : jsonDecode(text),
    ));
    final response = request.response;
    if (request.method == 'GET' && request.uri.path == '/v1/models' && models != null) {
      response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(models));
      return response.close();
    }
    final n = calls.length - 1;
    if (request.uri.path != '/v1/messages' || n >= replies.length) {
      response.statusCode = 404;
      return response.close();
    }
    final reply = replies[n];
    response.statusCode = reply.status;
    if (reply.body != null) {
      response
        ..headers.contentType = ContentType.json
        ..write(reply.body);
      return response.close();
    }
    response.headers.contentType = ContentType('text', 'event-stream');
    for (final event in reply.chunks) {
      response.write('event: ${event['type']}\ndata: ${jsonEncode(event)}\n\n');
      await response.flush();
    }
    await response.close();
  }
}

/// `message_start` with the input side of the usage.
Map<String, Object?> messageStart({int input = 10, int cacheRead = 0, int cacheWrite = 0}) => {
  'type': 'message_start',
  'message': {
    'id': 'msg_1',
    'type': 'message',
    'role': 'assistant',
    'content': <Object?>[],
    'usage': {
      'input_tokens': input,
      'cache_read_input_tokens': cacheRead,
      'cache_creation_input_tokens': cacheWrite,
      'output_tokens': 1,
    },
  },
};

/// A text block at [index], streamed as [parts].
List<Map<String, Object?>> textBlock(int index, List<String> parts) => [
  {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'text', 'text': ''},
  },
  for (final p in parts)
    {
      'type': 'content_block_delta',
      'index': index,
      'delta': {'type': 'text_delta', 'text': p},
    },
  {'type': 'content_block_stop', 'index': index},
];

/// A thinking block at [index] with [text] and its [signature].
List<Map<String, Object?>> thinkingBlock(int index, String text, String signature) => [
  {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'thinking', 'thinking': '', 'signature': ''},
  },
  {
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'thinking_delta', 'thinking': text},
  },
  {
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'signature_delta', 'signature': signature},
  },
  {'type': 'content_block_stop', 'index': index},
];

/// A tool_use block at [index]; its input streams as [json] fragments.
List<Map<String, Object?>> toolBlock(int index, String id, String name, List<String> json) => [
  {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'tool_use', 'id': id, 'name': name, 'input': <String, Object?>{}},
  },
  for (final j in json)
    {
      'type': 'content_block_delta',
      'index': index,
      'delta': {'type': 'input_json_delta', 'partial_json': j},
    },
  {'type': 'content_block_stop', 'index': index},
];

/// `message_delta` with the stop reason and the output tokens, then `message_stop`.
List<Map<String, Object?>> messageEnd(String reason, {int output = 5}) => [
  {
    'type': 'message_delta',
    'delta': {'stop_reason': reason, 'stop_sequence': null},
    'usage': {'output_tokens': output},
  },
  {'type': 'message_stop'},
];
