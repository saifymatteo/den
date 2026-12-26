import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'capabilities_test.dart' show call, toolResults;
import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// An extension with tools to start a loopback server whose handler pipes an
/// upstream through `den.http.open`, and to read what the handlers saw.
String relayExtension(Harness h, {List<String> capabilities = const ['http', 'http.serve']}) => h.extension('relay', '''
  local state = { hits = 0, write = "none" }
  local server
  den.tool({ name = "start", description = "", run = function(input)
    server = den.http.serve({ handler = function(req)
      state.hits = state.hits + 1
      if req.path == "/boom" then error("handler failed") end
      if req.path == "/echo" then
        req:respond({ status = 200, headers = { ["x-seen"] = req.method .. " " .. req.query .. " " .. req.headers["x-test"] } })
        req:write(req.body)
        req:finish()
        return
      end
      local res = den.http.open({ url = input.upstream })
      req:respond({ status = 200, headers = { ["content-type"] = "text/plain" } })
      if req.path == "/drop" then
        -- The disconnect can already show in the first write (Windows, #37).
        for i = 1, 100 do
          local ok, err = pcall(req.write, req, i == 1 and "first" or "more")
          if not ok then state.write = "raised: " .. tostring(err) break end
          den.sleep(50)
        end
        res:close()
        return
      end
      while true do
        local chunk = res:read()
        if chunk == nil then break end
        req:write(chunk)
      end
      req:finish()
    end })
    return server.url
  end })
  den.tool({ name = "report", description = "", run = function()
    return state.hits .. " " .. state.write
  end })
  den.tool({ name = "pipe", description = "", run = function(input, ctx)
    local res = den.http.open({ url = input.url })
    while true do
      local chunk = res:read()
      if chunk == nil then return "done" end
      ctx.output(chunk)
    end
  end })
''', capabilities: capabilities);

final _scripts = Expando<List<Map<String, Object?>>>();

/// Appends a tool-call reply and a closing reply to the script of [h]. The echo
/// provider counts replies from the start, so earlier replies stay.
void more(Harness h, Map<String, Object?> toolCall) {
  final list = _scripts[h] ??= [];
  list.addAll([
    {
      'tool_calls': [toolCall],
    },
    {'text': 'ok'},
  ]);
  h.script(list);
}

/// Runs the tool `start` and returns the server url.
Future<String> startRelay(Harness h, Core core, String upstream) async {
  more(h, call('s', 'start', {'upstream': upstream}));
  await prompt(core, 'start');
  return toolResults(h).last['content'] as String;
}

/// A raw-socket upstream that sends chunk i of [chunks] when `send(i)` is called,
/// and completes [closed] when the client closes its socket.
class Upstream {
  final ServerSocket server;
  final _release = <Completer<void>>[];
  final closed = Completer<void>();
  Upstream._(this.server);

  static Future<Upstream> start(List<List<int>> chunks) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final up = Upstream._(server);
    for (var i = 0; i < chunks.length; i++) {
      up._release.add(Completer<void>());
    }
    server.listen((socket) async {
      socket.listen(
        (_) {},
        onDone: () {
          if (!up.closed.isCompleted) up.closed.complete();
        },
        onError: (_) {
          if (!up.closed.isCompleted) up.closed.complete();
        },
      );
      socket.add(ascii.encode('HTTP/1.1 200 OK\r\ncontent-type: text/plain\r\ntransfer-encoding: chunked\r\n\r\n'));
      for (var i = 0; i < chunks.length; i++) {
        await up._release[i].future;
        socket
          ..add(ascii.encode('${chunks[i].length.toRadixString(16)}\r\n'))
          ..add(chunks[i])
          ..add(ascii.encode('\r\n'));
        await socket.flush().catchError((_) {});
      }
      socket.add(ascii.encode('0\r\n\r\n'));
      await socket.flush().catchError((_) {});
      await socket.close().catchError((_) {});
    });
    return up;
  }

  String get url => 'http://127.0.0.1:${server.port}/up';

  /// Lets chunk [i] go.
  void send(int i) => _release[i].complete();
}

void main() {
  test('a closed server frees what its handler refers to', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [call('s1', 'servers')],
        },
        {'text': 'Done.'},
      ]);
    // 100 handlers of 1 MB each do not fit in the 64 MB of an extension.
    final ext = h.extension(
      'servers',
      '''
      den.tool({ name = "servers", description = "", run = function()
        for i = 1, 100 do
          local history = string.rep("x", 1024 * 1024) .. i
          den.http.serve({ handler = function() return history end }):close()
        end
        return "ok"
      end })
    ''',
      capabilities: ['http.serve'],
    );
    final core = await h.core(extensions: [ext]);

    await prompt(core, 'go');

    expect(toolResults(h).single, {'id': 's1', 'content': 'ok', 'is_error': false});
  });

  test('an extension without http.serve gets the capability error; http alone does not grant it', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            call('s', 'start', {'upstream': 'http://127.0.0.1:1/'}),
          ],
        },
        {'text': 'ok'},
      ]);
    final core = await h.core(
      extensions: [
        relayExtension(h, capabilities: ['http']),
      ],
    );

    await prompt(core, 'go');

    final result = toolResults(h).single;
    expect(result['is_error'], true);
    expect(result['content'], contains('needs the "http.serve" capability'));
  });

  test(
    'the server listens on 127.0.0.1; a path outside the prefix or an Origin header gets 404 and skips Lua',
    () async {
      final h = Harness.create();
      final core = await h.core(extensions: [relayExtension(h)]);
      final url = await startRelay(h, core, 'http://127.0.0.1:1/');
      expect(url, matches(RegExp(r'^http://127\.0\.0\.1:\d+/[A-Za-z0-9_-]{43}$')));
      final client = HttpClient();
      addTearDown(client.close);

      Future<int> status(String url, {Map<String, String> headers = const {}}) async {
        final request = await client.postUrl(Uri.parse(url));
        headers.forEach(request.headers.set);
        final response = await request.close();
        await response.drain<void>();
        return response.statusCode;
      }

      final origin = Uri.parse(url).origin;
      expect(await status('$origin/nope/echo'), 404);
      expect(await status('$origin/'), 404);
      expect(await status('$url/echo', headers: {'origin': 'http://evil.example', 'x-test': 'a'}), 404);
      expect(await status('${url}x/echo'), 404);
      more(h, call('r', 'report'));
      await prompt(core, 'report');
      expect(toolResults(h).last['content'], '0 none');
      // A request inside the prefix reaches Lua with method, query and headers.
      final request = await client.postUrl(Uri.parse('$url/echo?a=1&b=2'));
      request.headers.set('x-test', 'yes');
      request.add(utf8.encode('héllo'));
      final response = await request.close();
      expect(response.statusCode, 200);
      expect(response.headers.value('x-seen'), 'POST a=1&b=2 yes');
      expect(await utf8.decodeStream(response), 'héllo');
    },
  );

  test('3 upstream chunks arrive at a Dart client chunk by chunk', () async {
    final up = await Upstream.start([utf8.encode('one'), utf8.encode('two'), utf8.encode('three')]);
    final h = Harness.create();
    final core = await h.core(extensions: [relayExtension(h)]);
    final url = await startRelay(h, core, up.url);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    // Dart sends a response head with the first body bytes, so chunk 0 goes first.
    up.send(0);
    final response = await (await client.postUrl(Uri.parse('$url/v1/messages'))).close();
    expect(response.statusCode, 200);
    final got = <String>[];
    final it = StreamIterator(response.transform(utf8.decoder));
    for (var i = 0; i < 3; i++) {
      if (i > 0) up.send(i); // the next chunk is sent only after the previous one arrived
      expect(await it.moveNext().timeout(const Duration(seconds: 5)), isTrue);
      got.add(it.current);
    }
    expect(await it.moveNext(), isFalse);
    expect(got, ['one', 'two', 'three']);
  });

  test('a multi-byte character split across two upstream chunks arrives intact', () async {
    final euro = utf8.encode('€');
    final up = await Upstream.start([
      [0x61, euro[0], euro[1]],
      [euro[2], 0x62],
    ]);
    final h = Harness.create();
    final core = await h.core(extensions: [relayExtension(h)]);
    final url = await startRelay(h, core, up.url);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    up
      ..send(0)
      ..send(1);

    final response = await (await client.postUrl(Uri.parse('$url/v1/messages'))).close();
    final chunks = await response.transform(utf8.decoder).toList();

    expect(chunks.join(), 'a€b');
    expect(chunks.join(), isNot(contains('�')));
  });

  test('req:write raises after the client disconnected; a handler error before respond gives 500', () async {
    final up = await Upstream.start([utf8.encode('x')]);
    final h = Harness.create();
    final core = await h.core(extensions: [relayExtension(h)]);
    final url = await startRelay(h, core, up.url);
    final client = HttpClient();

    up.send(0);
    final boom = await (await client.postUrl(Uri.parse('$url/boom'))).close();
    expect(boom.statusCode, 500);
    await boom.drain<void>();

    final response = await (await client.postUrl(Uri.parse('$url/drop'))).close();
    await response.first; // the first chunk arrived, then the client goes away
    client.close(force: true);
    var report = '';
    for (var i = 0; i < 50 && !report.contains('raised'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      more(h, call('r$i', 'report'));
      await prompt(core, 'report');
      report = toolResults(h).last['content'] as String;
    }
    expect(report, contains('raised'));
    expect(report, startsWith('2 '));
  });

  test('a cancel during a streaming read closes the sockets and ends the turn', () async {
    final up = await Upstream.start([utf8.encode('one'), utf8.encode('two')]);
    final h = Harness.create();
    // redact holds output until a line ends, and these chunks have none.
    final core = await h.core(extensions: [relayExtension(h)], disabled: {'den-look', 'redact'});
    final url = await startRelay(h, core, up.url);
    final before = h.entries.where((e) => e['type'] == 'assistant').length;
    more(h, call('p', 'pipe', {'url': '$url/v1/messages'}));
    up.send(0);
    final done = Completer<void>();
    final seen = <Map<String, Object?>>[];
    final sub = core.messages.listen((m) {
      seen.add(m);
      if (m['type'] == 'tool_output') core.send({'type': 'cancel'});
      if (m['type'] == 'turn_end') done.complete();
    });
    addTearDown(sub.cancel);
    core.send({'type': 'prompt', 'text': 'pipe'});

    await done.future.timeout(const Duration(seconds: 10));
    await up.closed.future.timeout(const Duration(seconds: 10));

    expect(seen.any((m) => m['type'] == 'error' && m['message'] == 'cancelled'), isTrue);
    expect(
      h.entries.where((e) => e['type'] == 'assistant'),
      hasLength(before + 1),
      reason: 'no model call after a cancel',
    );
  });
}
