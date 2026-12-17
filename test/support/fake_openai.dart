import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'harness.dart';

/// One answer of [FakeOpenAI] to a chat request: an SSE stream of [chunks]
/// (each one `data:` frame, then `data: [DONE]`), or [body] with [status].
class ChatReply {
  final List<Map<String, Object?>> chunks;
  final int status;
  final String? body;

  const ChatReply(this.chunks) : status = 200, body = null;
  const ChatReply.error(this.status, this.body) : chunks = const [];
}

/// A request the fake received; [body] is decoded JSON, or null for a GET.
typedef OpenAIRequest = ({String method, String path, Map<String, String> headers, Object? body});

/// A fake OpenAI Chat Completions API on loopback, under `/v1`.
/// `GET /v1/models` answers [models]; request N to `POST /v1/chat/completions`
/// gets reply N. It records every request.
class FakeOpenAI {
  final HttpServer _server;
  final List<ChatReply> replies;
  final Object? models;
  final received = <OpenAIRequest>[];

  FakeOpenAI._(this._server, this.replies, this.models);

  static Future<FakeOpenAI> start(List<ChatReply> replies, {Object? models}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeOpenAI._(server, replies, models);
    server.listen(fake._serve);
    addTearDown(() => server.close(force: true));
    return fake;
  }

  /// The `baseUrl` of a providers.json entry.
  String get url => 'http://127.0.0.1:${_server.port}/v1';

  /// The chat requests, in order.
  List<OpenAIRequest> get chats => [
    for (final r in received)
      if (r.path == '/v1/chat/completions') r,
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
    final n = chats.length - 1;
    if (request.uri.path != '/v1/chat/completions' || n >= replies.length) {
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
    for (final chunk in reply.chunks) {
      response.write('data: ${jsonEncode(chunk)}\n\n');
      await response.flush();
    }
    response.write('data: [DONE]\n\n');
    await response.close();
  }
}

/// A chunk with a text delta.
Map<String, Object?> textChunk(String text) => {
  'choices': [
    {
      'index': 0,
      'delta': {'content': text},
    },
  ],
};

/// A chunk with one tool call delta: [id] and [name] start a call, later
/// chunks of the same [index] add [arguments].
Map<String, Object?> toolChunk(int index, {String? id, String? name, String arguments = ''}) => {
  'choices': [
    {
      'index': 0,
      'delta': {
        'tool_calls': [
          {
            'index': index,
            'id': ?id,
            if (id != null) 'type': 'function',
            'function': {'name': ?name, 'arguments': arguments},
          },
        ],
      },
    },
  ],
};

/// The chunk that ends a choice with [reason] (`stop`, `tool_calls`, `length`).
Map<String, Object?> finishChunk(String reason) => {
  'choices': [
    {'index': 0, 'delta': <String, Object?>{}, 'finish_reason': reason},
  ],
};

/// The last chunk of a stream with `include_usage`: no choices, only usage.
Map<String, Object?> usageChunk(int prompt, int completion, {int cached = 0}) => {
  'choices': <Object?>[],
  'usage': {
    'prompt_tokens': prompt,
    'completion_tokens': completion,
    'total_tokens': prompt + completion,
    'prompt_tokens_details': {'cached_tokens': cached},
  },
};

/// The API key of [providersFile], in `$LOCAL_KEY`.
const testKey = 'sk-test-0123456789-secret';

/// Writes `providers.json` with [providers] into a fake home of [h] and points
/// HOME there. `$LOCAL_KEY` holds [testKey].
void providersFile(Harness h, Map<String, Object?> providers) {
  final home = '${h.root.path}/home';
  Directory('$home/.den').createSync(recursive: true);
  File('$home/.den/providers.json').writeAsStringSync(jsonEncode({'providers': providers}));
  h.vars
    ..['HOME'] = home
    ..['USERPROFILE'] = home
    ..['LOCAL_KEY'] = testKey;
}
