import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/list_text.dart';
import 'package:test/test.dart';

import 'command_list_test.dart' show act;
import 'commands_test.dart' show choices, commands;
import 'reload_test.dart' show reload;
import 'support/fake_mcp.dart';
import 'support/harness.dart';

late String _exe;

/// Writes mcp.json with [servers].
Harness _setup(Map<String, Object?> servers, {Map<String, Object?> extra = const {}}) {
  final h = Harness.create();
  _config(h).writeAsStringSync(jsonEncode({'mcpServers': servers, ...extra}));
  return h;
}

File _config(Harness h) => File('${h.dataDir}/mcp.json');

Map<String, Object?> _stdio(Harness? h, String mode, {Map<String, Object?> env = const {}}) => {
  'command': _exe,
  'args': [mode],
  'env': {...env, if (h != null) 'FAKE_MCP_LOG': '${h.root.path}/mcp.log'},
};

/// Runs `/mcp [args]`; returns its text, its list as text, or the error.
Future<String> _mcp(Core core, [String args = '']) async {
  String? error;
  final sub = core.messages.where((m) => m['type'] == 'error').listen((m) => error = '${m['message']}');
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': 'mcp', 'args': args});
  final end = await done;
  await sub.cancel();
  final list = end['list'];
  return list is Map ? listText(list) : '${end['text'] ?? error}';
}

/// Runs one tool call and returns its result.
Future<Map<String, Object?>> _call(Harness h, Core core, String tool, Map<String, Object?> input) async {
  final n = h.entries.where((e) => e['type'] == 'assistant').length;
  h.script([
    for (var i = 0; i < n; i++) {'text': ''},
    {
      'tool_calls': [
        {'id': 'c$n', 'name': tool, 'input': input},
      ],
    },
    {'text': 'Done.'},
  ]);
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  final result = core.messages.firstWhere((m) => m['type'] == 'tool_result');
  core.send({'type': 'prompt', 'text': 'go'});
  await done;
  return result;
}

/// An MCP server over HTTP. [events] sends answers as SSE; [session] is the id a legacy server gives.
class _HttpMcp {
  _HttpMcp(this._server, String mode) : fake = FakeMcp(mode);
  final HttpServer _server;
  final FakeMcp fake;
  final seen = <({String method, Map<String, String> headers, String body})>[];
  bool events = false;
  String? session;
  int? refuse;

  /// The server answers only after this.
  Future<void>? ready;

  String get url => 'http://127.0.0.1:${_server.port}/mcp';

  static Future<_HttpMcp> start(String mode) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final http = _HttpMcp(server, mode);
    server.listen(http._serve);
    return http;
  }

  Future<void> _serve(HttpRequest request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(', '));
    final body = await utf8.decodeStream(request);
    await ready;
    seen.add((method: request.method, headers: headers, body: body));
    final response = request.response;
    Future<void> end(int status, [String text = '']) {
      response.statusCode = status;
      response.write(text);
      return response.close();
    }

    if (refuse != null) return end(refuse!, 'refused ${headers['authorization']}');
    if (request.method == 'DELETE') return end(200);
    final message = jsonDecode(body) as Map<String, Object?>;
    final method = message['method'];
    if (fake.mode != 'modern' && method != 'initialize') {
      if (headers['mcp-session-id'] == null) return end(400, 'no session');
      if (headers['mcp-session-id'] != session) return end(404);
    }
    if (method == 'initialize' && session != null) response.headers.set('Mcp-Session-Id', session!);
    final answer = fake.answer(message);
    if (answer == null) return end(202);
    if (!events) {
      response.headers.contentType = ContentType.json;
      return end(200, jsonEncode(answer));
    }
    response.headers.set('content-type', 'text/event-stream');
    const note = '{"jsonrpc":"2.0","method":"notifications/message","params":{}}';
    return end(200, ': hello\r\n\r\ndata: $note\r\n\r\nevent: message\r\ndata: ${jsonEncode(answer)}\r\n\r\n');
  }
}

void main() {
  setUpAll(() async {
    final dir = Directory.systemTemp.createTempSync('den_fake_mcp_');
    _exe = '${dir.path}/mcp${Platform.isWindows ? '.exe' : ''}';
    final built = await Process.run(Platform.resolvedExecutable, [
      ...['compile', 'exe', 'test/support/fake_mcp.dart', '-o', _exe],
    ]);
    if (built.exitCode != 0) throw StateError('cannot compile the fake MCP server: ${built.stderr}');
    addTearDown(() => deleteTemp(dir));
  });

  for (final mode in ['modern', 'legacy', 'silent', 'strict']) {
    test('a $mode stdio server gives its tools to the model', () async {
      final h = _setup({'fake': _stdio(null, mode)});
      final core = await h.core();
      expect(await _mcp(core), '● fake  on, 5 tools');
      final result = await _call(h, core, 'mcp__fake__echo', {'text': 'héllo'});
      expect(result['content'], 'echo: héllo\n[image left out: den shows only text of MCP tools]');
      expect(result['is_error'], isFalse);
      final bad = await _call(h, core, 'mcp__fake__echo', {'text': 'bad'});
      expect((bad['content'], bad['is_error']), ('bad text', true));
    });
  }

  test('every tool name fits every provider, also a long one with a dot', () async {
    final h = _setup({'fake': _stdio(null, 'modern')});
    final core = await h.core();
    await _mcp(core);
    final names = core.registry.tools.keys.where((n) => n.startsWith('mcp__')).toList();
    expect(names, hasLength(5));
    expect(names, everyElement(matches(r'^[a-zA-Z0-9_]{1,50}$')));
    final long = names.singleWhere((n) => n.contains('a_name'));
    expect((await _call(h, core, long, {'text': 'x'}))['content'], startsWith('a.name-that-is'));
  });

  test('env takes variables and commands; a missing variable names itself', () async {
    final h = _setup({
      'fake': _stdio(null, 'modern', env: {'SECRET': r'x-${TOKEN}'}),
      'shell': _stdio(null, 'modern', env: {'SECRET': '!echo from-command'}),
      'none': _stdio(null, 'modern', env: {'SECRET': r'${NOT_THERE}'}),
    });
    h.vars['TOKEN'] = 'abc';
    final core = await h.core(disabled: const {'redact'});
    expect(await _mcp(core), contains('✗ none: environment variable NOT_THERE is not set  failed'));
    expect((await _call(h, core, 'mcp__fake__env', {}))['content'], startsWith('x-abc '));
    expect((await _call(h, core, 'mcp__shell__env', {}))['content'], startsWith('from-command '));
  });

  test('the servers of pi do not count', () async {
    final h = _setup({});
    final pi = '${h.root.path}/home/.pi/agent';
    h.vars.addAll({'HOME': '${h.root.path}/home', 'PI_CODING_AGENT_DIR': pi});
    File('$pi/mcp.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"mcpServers": {"other": {"command": "x", "enabled": false}}}');
    expect(await _mcp(await h.core()), startsWith('No MCP servers'));
  });

  test('a cancel stops a tool that hangs, and tells the server', () async {
    final h = Harness.create();
    _config(h).writeAsStringSync(
      jsonEncode({
        'mcpServers': {'fake': _stdio(h, 'modern')},
      }),
    );
    final core = await h.core();
    final started = core.messages.firstWhere((m) => m['type'] == 'tool_call');
    final result = _call(h, core, 'mcp__fake__hang', {'text': 'x'});
    await started;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final watch = Stopwatch()..start();
    core.send({'type': 'cancel'});
    expect((await result)['content'], 'fake: cancelled');
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    // The server lives on.
    expect((await _call(h, core, 'mcp__fake__echo', {'text': 'x'}))['content'], startsWith('echo: x'));

    await core.close();
    final log = File('${h.root.path}/mcp.log').readAsStringSync();
    expect(log, contains('notifications/cancelled'));
    expect(log.trim(), endsWith('"closed"'), reason: 'den closes the input at the exit');
  });

  test('a timeout ends a call, and a server that crashed starts again', () async {
    final h = _setup({
      'fake': {..._stdio(null, 'legacy'), 'timeout': 0.2},
    });
    final core = await h.core();
    await _mcp(core);
    expect((await _call(h, core, 'mcp__fake__hang', {}))['content'], contains('no answer after'));
    expect(
      (await _call(h, core, 'mcp__fake__crash', {}))['content'],
      allOf(contains('exit code 3'), contains('crashed on request')),
    );
    expect((await _call(h, core, 'mcp__fake__echo', {'text': 'back'}))['content'], startsWith('echo: back'));
  });

  test('a server can change its tools', () async {
    final h = _setup({'fake': _stdio(null, 'legacy')});
    final core = await h.core();
    await _mcp(core);
    await _call(h, core, 'mcp__fake__echo', {'text': 'grow'});
    for (var i = 0; i < 100 && !core.registry.tools.containsKey('mcp__fake__extra'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(core.registry.tools, contains('mcp__fake__extra'));
  });

  test('/mcp turns a server on and off, and keeps the rest of the file', () async {
    final h = _setup(
      {
        'fake': {..._stdio(null, 'modern'), 'enabled': false},
      },
      extra: {'later': 1},
    );
    final before = jsonDecode(_config(h).readAsStringSync()) as Map;
    final core = await h.core();
    expect(await _mcp(core), '○ fake  off');
    expect((await commands(core)).keys, contains('mcp'));

    expect(await _mcp(core, 'on fake'), 'fake: on, 5 tools');
    expect(core.registry.tools, contains('mcp__fake__echo'));
    final written = _config(h).readAsStringSync();
    ((before['mcpServers'] as Map)['fake'] as Map)['enabled'] = true;
    expect(jsonDecode(written), before);
    expect(written, contains('\n      "enabled": true'), reason: 'one member per line');
    expect(await _mcp(await h.core()), startsWith('● fake  on'));
    for (final subcommand in ['on', 'off', 'restart']) {
      expect(await choices(core, 'mcp', subcommand), [
        {'value': 'fake', 'description': 'on, 5 tools'},
      ]);
    }

    expect(await _mcp(core, 'off fake'), startsWith('fake: off'));
    expect(core.registry.tools.keys, isNot(contains(startsWith('mcp__'))));
    expect(await _mcp(core, 'restart fake'), 'fake: off', reason: 'a server that is off stays off');
    expect(await _mcp(core, 'on nope'), '/mcp on does not accept "nope"; it accepts: fake');
    expect(await _mcp(core, 'nope'), contains('it accepts: on <server>, off <server>, restart <server>'));

    _config(h).writeAsStringSync('{}');
    expect(await _mcp(await h.core()), contains('No MCP servers'));
  });

  test('/mcp is a list: enter turns a server on or off, ctrl+r restarts it', () async {
    final h = _setup({
      'broken': {'command': 'no-such-program-here'},
      'fake': {..._stdio(null, 'modern'), 'enabled': false},
    });
    final core = await h.core();
    final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'mcp'});
    final list = (await end)['list'] as Map;
    expect(list['actions'], [
      {'key': 'enter', 'label': 'on or off'},
      {'key': 'ctrl+r', 'label': 'restart'},
    ]);
    Map<Object?, Object?> row(Map<Object?, Object?> message, String id) =>
        ((message['list'] as Map)['rows'] as List).cast<Map<Object?, Object?>>().singleWhere((r) => r['id'] == id);
    final broken = row({'list': list}, 'broken');
    expect(broken, allOf(containsPair('mark', '✗'), containsPair('color', 'bad')));
    expect(broken['label'], allOf(startsWith('broken: '), contains('no-such-program-here')));

    // What the list does next, and the states that it asks the client to show.
    final changes = <Object?>[];
    core.messages.where((m) => m['type'] == 'list_changed').listen((m) => changes.add(m['command']));
    final on = await act(core, 'mcp', 'enter', 'fake');
    expect((on['text'], on['problem']), (null, null));
    expect(row(on, 'fake'), allOf(containsPair('mark', '●'), containsPair('color', 'good')));
    expect(changes, allOf(isNotEmpty, everyElement('mcp')));
    expect(core.registry.tools, contains('mcp__fake__echo'));

    final again = await act(core, 'mcp', 'ctrl+r', 'fake');
    expect(row(again, 'fake')['values'], [
      {'text': 'on, 5 tools', 'color': 'dim'},
    ]);
    final failed = await act(core, 'mcp', 'ctrl+r', 'broken');
    expect(failed['text'], allOf(startsWith('broken: failed\n  '), contains('no-such-program-here')));

    expect(row(await act(core, 'mcp', 'enter', 'fake'), 'fake')['mark'], '○');
    expect((await act(core, 'mcp', 'ctrl+r', 'fake'))['problem'], 'fake is off; enter turns it on');
    expect(_config(h).readAsStringSync(), contains('"enabled": false'));
  });

  test('in the TUI, /mcp does not wait for a server that still starts', () async {
    final http = await _HttpMcp.start('modern');
    final ready = Completer<void>();
    http.ready = ready.future;
    final h = _setup({
      'web': {'url': http.url},
    });
    final core = await h.core(interactive: true);
    expect(await _mcp(core), '◌ web  connecting');
    final on = core.messages.firstWhere((m) => m['type'] == 'list_changed');
    ready.complete();
    await on;
    expect(await _mcp(core), '● web  on, 5 tools');
  });

  test('a config that is not valid is named and never overwritten', () async {
    final h = _setup({});
    _config(h).writeAsStringSync('{"mcpServers": ');
    final core = await h.core();
    expect(await _mcp(core), contains('cannot read ${h.dataDir}'));
    expect('${core.info['status']}', contains('MCP'));
    expect(_config(h).readAsStringSync(), '{"mcpServers": ');
  });

  test('a modern HTTP server gets the headers of the protocol', () async {
    final http = await _HttpMcp.start('modern');
    final h = _setup({
      'web': {
        'url': http.url,
        'headers': {'Authorization': r'Bearer ${TOKEN}'},
      },
    });
    h.vars['TOKEN'] = 'abc-123';
    final core = await h.core();
    expect(await _mcp(core), '● web  on, 5 tools');
    expect((await _call(h, core, 'mcp__web__echo', {'text': 'héllo'}))['content'], startsWith('echo: héllo'));
    final call = http.seen.last.headers;
    expect(call, containsPair('authorization', 'Bearer abc-123'));
    expect(call, containsPair('mcp-protocol-version', modernVersion));
    expect(call, containsPair('mcp-method', 'tools/call'));
    expect(call, containsPair('mcp-name', 'echo'));
    expect(call, containsPair('mcp-param-text', '=?base64?${base64.encode(utf8.encode('héllo'))}?='));
    await _call(h, core, 'mcp__web__echo', {'text': 'plain'});
    expect(http.seen.last.headers, containsPair('mcp-param-text', 'plain'));
  });

  test('a legacy HTTP server works with a session and SSE, also after it forgot the session', () async {
    final http = await _HttpMcp.start('legacy')
      ..events = true
      ..session = 'one';
    final h = _setup({
      'web': {'url': http.url},
    });
    final core = await h.core();
    expect(await _mcp(core), '● web  on, 5 tools');
    expect((await _call(h, core, 'mcp__web__echo', {'text': 'a'}))['content'], startsWith('echo: a'));
    expect(http.seen.last.headers, containsPair('mcp-protocol-version', '2025-06-18'));
    expect(http.seen.last.headers.keys, isNot(contains('mcp-method')));

    http.session = 'two';
    expect((await _call(h, core, 'mcp__web__echo', {'text': 'b'}))['content'], startsWith('echo: b'));
    await core.close();
    expect(http.seen.last.method, 'DELETE');
    expect(http.seen.last.headers, containsPair('mcp-session-id', 'two'));
  });

  test('a server that wants a sign-in says so, and no error shows the token', () async {
    final http = await _HttpMcp.start('modern')
      ..refuse = 401;
    final h = _setup({
      'web': {
        'url': http.url,
        'headers': {'Authorization': 'Bearer abc-123'},
      },
      'sse': {'type': 'sse', 'url': http.url},
      'both': {'command': 'x', 'url': http.url},
    });
    final text = await _mcp(await h.core());
    expect(text, contains('HTTP 401'));
    expect(text, contains('type sse is not supported'));
    expect(text, contains('it needs a command or a url'));
    expect(text, isNot(contains('abc-123')));
  });

  test('the tools have the same order whichever server answers first, so the prompt cache holds', () async {
    final servers = {'one': await _HttpMcp.start('modern'), 'two': await _HttpMcp.start('modern')};
    final h = _setup({
      for (final MapEntry(:key, :value) in servers.entries) key: {'url': value.url},
    });
    final mirror = h.extension('mirror', '''
      den.provider({ name = "mirror", context_window = 100000, stream = function(request, emit)
        emit({ type = "text", text = den.json.encode(request.tools) })
      end })
    ''');

    final sent = <Object?>[];
    for (final (first, second) in [('one', 'two'), ('two', 'one')]) {
      final free = Completer<void>();
      servers[first]!.ready = null;
      servers[second]!.ready = free.future;
      final core = await h.core(extensions: [mirror], provider: 'mirror');
      while (!core.registry.tools.containsKey('mcp__${first}__crash')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      free.complete();
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': 'go'});
      sent.add((await end)['text']);
      await core.close();
    }

    expect(sent.first, allOf(contains('mcp__one__echo'), contains('mcp__two__echo')));
    expect(sent.last, sent.first);
  });

  test('den -p waits for the servers before the first call to the model', () async {
    final h = _setup({'fake': _stdio(null, 'strict')});
    h.script([
      {
        'tool_calls': [
          {
            'id': 'c',
            'name': 'mcp__fake__echo',
            'input': {'text': 'hi'},
          },
        ],
      },
      {'text': 'Done.'},
    ]);
    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', 'go']);
    expect((code, out, err), (0, 'Done.\n', ''));
    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], startsWith('echo: hi'));
  });

  group('with a tool that finds deferred tools,', () {
    /// A tool that runs the Lua source in its input, as `codemode` of den-extensions does.
    String finder(Harness h) => h.extension(
      'finder',
      '''
      den.tool({ name = "finder", finds_deferred = true, run = function(input, call)
        return tostring(load(input.lua, "=lua", "t", { call = call, den = den, table = table, ipairs = ipairs })())
      end })
    ''',
      capabilities: ['tools'],
    );

    /// Runs [lua] in the finder and returns the result.
    Future<Object?> find(Harness h, Core core, String lua) async {
      await _call(h, core, 'finder', {'lua': lua});
      final result = h.entries.lastWhere((e) => e['type'] == 'tool_result');
      return (result['data'] as Map)['content'];
    }

    /// Answers each prompt with the system prompt, the names of the tools and the messages in the request.
    String mirror(Harness h) => h.extension('mirror', '''
      den.provider({ name = "mirror", context_window = 100000, stream = function(request, emit)
        emit({ type = "text", text = den.json.encode({ request.system, request.tools, request.messages }) })
      end })
    ''');

    /// The request of a turn: the system prompt, the names of the tools, and the last message.
    Future<({String system, List<Object?> tools, String last, String start})> request(Core core) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': 'go'});
      final [system, tools, messages] = jsonDecode('${(await end)['text']}') as List;
      return (
        system: '$system',
        tools: [for (final tool in tools as List) (tool as Map)['name']],
        last: jsonEncode((messages as List).last),
        start: jsonEncode([system, tools]),
      );
    }

    test('the system prompt has one line for each server in place of its tools', () async {
      final h = _setup({
        'docs': {..._stdio(null, 'modern'), 'description': 'Search the docs.\nAnd more.'},
        'shown': {..._stdio(null, 'modern'), 'direct': true},
        'bare': _stdio(null, 'modern'),
        'off': {..._stdio(null, 'modern'), 'enabled': false},
      });
      final core = await h.core(extensions: [finder(h), mirror(h)], provider: 'mirror', disabled: {'context'});
      final sent = await request(core);
      expect(
        sent.system,
        endsWith(
          '# MCP servers\n'
          'The tools of these servers are not in your list of tools. Use `finder` to look them up and to call them.\n'
          '- bare\n'
          '- docs: Search the docs. And more.',
        ),
      );
      expect(sent.tools.where((name) => '$name'.startsWith('mcp__')), hasLength(5));
      expect(sent.tools, contains('mcp__shown__echo'));

      final context = core.messages.firstWhere((m) => m['type'] == 'context');
      core.send({'type': 'context'});
      final titles = [for (final part in (await context)['parts'] as List) (part as Map)['title']];
      expect(titles, containsAll(['system · mcp', 'tools · mcp (5)']));
    });

    test('a server that connects late, or drops, changes nothing in the request', () async {
      final http = await _HttpMcp.start('modern');
      final ready = Completer<void>();
      http.ready = ready.future;
      final h = _setup({
        'web': {'url': http.url},
        'fake': _stdio(null, 'modern'),
      });
      final core = await h.core(extensions: [finder(h), mirror(h)], provider: 'mirror');
      final watch = Stopwatch()..start();
      final before = await request(core);
      expect(watch.elapsed, lessThan(const Duration(seconds: 8)), reason: 'the first prompt does not wait');
      expect(core.registry.tools, isNot(contains('mcp__web__echo')));

      ready.complete();
      expect(await _mcp(core), isNotEmpty);
      while (!core.registry.tools.containsKey('mcp__web__echo')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect((await request(core)).start, before.start);

      http.refuse = 401;
      await _mcp(core, 'restart web');
      expect(core.registry.tools, isNot(contains('mcp__web__echo')));
      final after = await request(core);
      expect(after.start, before.start);
      expect(after.last, isNot(contains('MCP')));
    });

    test('/mcp off and on leave the system prompt, and tell the model in a message', () async {
      final h = _setup({'a': _stdio(null, 'modern'), 'b': _stdio(null, 'modern')});
      final core = await h.core(extensions: [finder(h), mirror(h)], provider: 'mirror');
      final before = await request(core);
      expect(before.last, isNot(contains('MCP')));
      await _mcp(core, 'off a');
      final off = await request(core);
      expect(off.start, before.start);
      expect(off.last, contains(r'The MCP servers changed. `finder` now has the tools of these:\n- b"'));
      expect((await request(core)).last, isNot(contains('MCP')), reason: 'the model knows it');
      await _mcp(core, 'off b');
      expect((await request(core)).last, contains('There are no MCP servers any more.'));
      await _mcp(core, 'on a');
      await _mcp(core, 'on b');
      final on = await request(core);
      expect(on.start, before.start);
      expect(on.last, contains(r'these:\n- a\n- b"'));
    });

    test('when the finder goes, a reload puts the tools into the request', () async {
      final h = _setup({'fake': _stdio(null, 'modern')});
      final dir = finder(h);
      final core = await h.core(extensions: [dir, mirror(h)], provider: 'mirror');
      expect((await request(core)).system, contains('- fake'));
      await _mcp(core, 'off fake');
      expect((await request(core)).last, contains('no MCP servers'));
      await _mcp(core, 'on fake');

      File('$dir/init.lua').writeAsStringSync('');
      await reload(core);
      final sent = await request(core);
      expect(sent.system, isNot(contains('MCP servers')));
      expect(sent.tools, contains('mcp__fake__echo'));
      expect(sent.last, isNot(contains('MCP')));
    });

    test('--tools decides which servers the model hears of', () async {
      final h = _setup({'a': _stdio(null, 'modern'), 'b-c': _stdio(null, 'modern')});
      final extensions = ['-e', finder(h), '-e', mirror(h)];
      Future<String> sent(String tools) async {
        final (code, out, err) = await h.cli([...extensions, '--provider', 'mirror', '--tools', tools, '-p', 'go']);
        expect((code, err), (0, ''));
        return out;
      }

      expect(await sent('read,finder'), isNot(contains('MCP')));
      expect(await sent('finder,mcp__b_c__echo'), allOf(contains(r'call them.\n- b-c'), isNot(contains('- a'))));
      // Without the finder, the tools are in the request.
      expect(await sent('read,mcp__a__echo'), allOf(contains('The echo tool'), isNot(contains('MCP servers'))));
    });

    test('a call and a lookup wait for a server that still starts', () async {
      final h = _setup({});
      Future<Core> start({int? refuse}) async {
        final http = await _HttpMcp.start('modern');
        final ready = Completer<void>();
        http
          ..ready = ready.future
          ..refuse = refuse;
        _config(h).writeAsStringSync(
          jsonEncode({
            'mcpServers': {
              'web': {'url': http.url},
            },
          }),
        );
        final core = await h.core(extensions: [finder(h)]);
        core.messages.firstWhere((m) => m['type'] == 'tool_call').then((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          ready.complete();
        }).ignore();
        return core;
      }

      Future<Object?> result(String lua, {int? refuse}) async {
        final core = await start(refuse: refuse);
        final found = await find(h, core, lua);
        await core.close();
        Directory('${h.dataDir}/sessions').deleteSync(recursive: true);
        return found;
      }

      const call = 'return call.run("mcp__web__echo", { text = "hi" }).content';
      const lookup = '''
        local tools, notes = den.deferred_tools("web")
        return #tools .. " " .. table.concat(notes)''';
      expect(await result(call), startsWith('echo: hi'));
      expect(await result(lookup), '5 ');
      expect(await result(call, refuse: 401), startsWith('blocked: web did not start: HTTP 401: set a token'));
      expect(await result(lookup, refuse: 401), startsWith('0 web did not start: HTTP 401: set a token'));
    });

    test('a cancel ends the wait for a server', () async {
      final http = await _HttpMcp.start('modern')
        ..ready = Completer<void>().future;
      final h = _setup({
        'web': {'url': http.url},
      });
      final core = await h.core(extensions: [finder(h)]);
      for (final lua in ['call.run("mcp__web__echo")', 'den.deferred_tools("web")', 'den.deferred_tools()']) {
        final started = core.messages.firstWhere((m) => m['type'] == 'tool_call');
        final result = find(h, core, 'return $lua');
        await started;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final watch = Stopwatch()..start();
        core.send({'type': 'cancel'});
        await result;
        expect(watch.elapsed, lessThan(const Duration(seconds: 5)), reason: lua);
      }
    });

    test('a call and a lookup say that a server is off or shown', () async {
      final h = _setup({
        'off': {..._stdio(null, 'modern'), 'enabled': false},
        'shown': {..._stdio(null, 'modern'), 'direct': true},
      });
      final core = await h.core(extensions: [finder(h)]);
      expect(
        await find(h, core, 'return call.run("mcp__off__echo").content'),
        'blocked: off is turned off; the user can turn it on with /mcp',
      );
      const notes = '''
        local _, off = den.deferred_tools("off")
        local _, shown = den.deferred_tools("shown")
        local _, all = den.deferred_tools()
        return off[1] .. "; " .. shown[1] .. "; " .. #all''';
      expect(
        await find(h, core, notes),
        'off is turned off; the user can turn it on with /mcp; the tools of shown are in your list of tools: call them from there; 0',
      );
      expect(await find(h, core, 'return call.run("mcp__shown__nope").content'), 'unknown tool "mcp__shown__nope"');
    });

    test('servers whose tools have the same name do not mix', () async {
      final h = _setup({
        for (final name in ['a', 'b']) name: _stdio(null, 'modern', env: {'SECRET': 'of $name'}),
      });
      final core = await h.core(extensions: [finder(h)]);
      final texts = await find(h, core, '''
        local out = {}
        for i, name in ipairs({ "a", "b" }) do out[i] = call.run("mcp__" .. name .. "__env").content end
        return table.concat(out, "|") .. "|" .. #den.deferred_tools() .. "|" .. #den.deferred_tools("b")''');
      expect('$texts'.split('|'), [startsWith('of a '), startsWith('of b '), '10', '5']);
    });

    test('calls at the same time to one stdio server get their own answers', () async {
      final h = _setup({'fake': _stdio(null, 'modern')});
      final core = await h.core(extensions: [finder(h)]);
      // The server answers the first two only after it got the third.
      expect(
        await find(h, core, '''
          local calls = {}
          for i, text in ipairs({ "hold", "hold", "3", "4", "5", "6", "7", "8" }) do
            calls[i] = { name = "mcp__fake__echo", input = { text = text } }
          end
          calls[2].name = "mcp__fake__env"
          local out = {}
          for i, result in ipairs(call.run_all(calls)) do out[i] = result.content:match("^[^\\n]*") end
          return table.concat(out, "|")'''),
        allOf(startsWith('echo: hold|'), endsWith('|echo: 3|echo: 4|echo: 5|echo: 6|echo: 7|echo: 8')),
      );
    });

    test('a long result reaches a script whole, and the model cut', () async {
      final h = _setup({'fake': _stdio(null, 'modern')});
      final core = await h.core(extensions: [finder(h)]);
      await _mcp(core);
      Future<Object?> size(int bytes) => find(h, core, '''
        local result = call.run("mcp__fake__echo", { text = "big $bytes" })
        return result.is_error and result.content or #den.json.decode(result.content).data''');
      expect(await size(1000000), '999989');
      expect(await size(4 * 1024 * 1024), '${4 * 1024 * 1024 - 11}');
      expect(
        await size(4 * 1024 * 1024 + 1),
        'fake: the result has 4194305 bytes, and a script can get 4194304. Ask for less',
      );
      final direct = (await _call(h, core, 'mcp__fake__echo', {'text': 'big 1000000'}))['content'];
      expect(direct, endsWith('\n[cut: the first 51200 of 1000000 bytes]'));
    });
  });
}
