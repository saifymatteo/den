import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/fake_http.dart';
import 'support/harness.dart';

/// A provider that answers with the system prompt it received.
const _systemMirror = r'''
  den.provider({ name = "system", context_window = 1000, stream = function(request, emit)
    emit({ type = "text", text = request.system })
  end })
''';

const _bankPath = '/v1/default/banks/coding-agent%3A%3Amyproj';

/// Writes `$home/.hindsight/coding-agent.json` with [config] and makes the
/// work dir a git worktree of `myproj`. Returns the env for the core.
Map<String, String> hindsightHome(Harness h, Map<String, Object?> config) {
  final home = '${h.root.path}/home';
  File('$home/.hindsight/coding-agent.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(jsonEncode(config));
  h.file('.git', 'gitdir: ${h.root.path}/myproj/.git/worktrees/work\n');
  return {'HOME': home};
}

Map<String, Object?> selfHosted(FakeHttp server, [Map<String, Object?> extra = const {}]) => {
  'serverMode': 'self-hosted',
  'apiUrl': '${server.url}/',
  'apiToken': 'secret-token',
  ...extra,
};

void main() {
  test('recall before a turn: the memories reach the provider request, with the bearer token', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories/recall': answer({
        'results': [
          {'text': 'den uses Lua extensions.'},
          {'text': 'Tests use fake servers.', 'proof_count': 2},
        ],
      }),
    });
    final h = Harness.create();
    final env = hindsightHome(h, selfHosted(server));
    final core = await h.core(extensions: [h.extension('system', _systemMirror)], provider: 'system', env: env);

    final seen = await prompt(core, 'how are tests written?');

    final system = seen.last['text'] as String;
    expect(system, contains('- den uses Lua extensions.'));
    expect(system, contains('- Tests use fake servers. (sources: 2)'));
    final recall = server.received.firstWhere((r) => r.path.endsWith('/memories/recall'));
    expect(recall.method, 'POST');
    expect(recall.headers['authorization'], 'Bearer secret-token');
    expect(jsonDecode(recall.body), containsPair('query', 'how are tests written?'));
    expect(seen.where((m) => m['type'] == 'error'), isEmpty);
  });

  test('a slow recall (over 5 s, like the self-hosted server) still reaches the system prompt', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories/recall': answer({
        'results': [
          {'text': 'Slow but here.'},
        ],
      }, delay: const Duration(milliseconds: 5500)),
    });
    final h = Harness.create();
    final env = hindsightHome(h, selfHosted(server));
    final core = await h.core(extensions: [h.extension('system', _systemMirror)], provider: 'system', env: env);

    final seen = await prompt(core, 'anything');

    expect(seen.last['text'] as String, contains('- Slow but here.'));
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('stop retains the session as one async document with the session id', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories': answer({'operation_id': 'op1'}),
    });
    final h = Harness.create()
      ..script([
        {'text': 'Use fake servers.'},
      ]);
    final core = await h.core(env: hindsightHome(h, selfHosted(server)));

    await prompt(core, 'how are tests written?');
    // Retain runs after turn_end.
    while (!server.received.any((r) => r.path == '$_bankPath/memories')) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final retain = server.received.singleWhere((r) => r.path == '$_bankPath/memories');
    final body = jsonDecode(retain.body) as Map;
    expect(body['async'], true);
    final item = (body['items'] as List).single as Map;
    expect(item['document_id'], core.info['id']);
    expect(item['content'], allOf(contains('how are tests written?'), contains('Use fake servers.')));
  });

  test('a resumed session retains the whole document, earlier turns included', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories': answer({'operation_id': 'op1'}),
    });
    final h = Harness.create()
      ..script([
        {'text': 'First answer.'},
        {'text': 'Second answer.'},
      ]);
    final env = hindsightHome(h, selfHosted(server));
    final first = await h.core(env: env);
    await prompt(first, 'first question');
    final id = first.info['id'] as String;
    server.received.clear();

    final core = await h.core(env: env, resume: id);
    await prompt(core, 'second question');
    bool isSecond(r) => r.path == '$_bankPath/memories' && r.body.contains('second question');
    while (!server.received.any(isSecond)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final retain = server.received.firstWhere(isSecond);
    final item = ((jsonDecode(retain.body) as Map)['items'] as List).single as Map;
    expect(item['document_id'], id);
    expect(item['content'], allOf(contains('first question'), contains('First answer.'), contains('second question')));
  });

  test('the reflect tool returns the server text as the tool result', () async {
    final server = await FakeHttp.start({
      '$_bankPath/reflect': answer({'text': 'Because ADR 0001 says so.'}),
    });
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'reflect',
              'input': {'query': 'why JSON strings?'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core(env: hindsightHome(h, selfHosted(server)));

    await prompt(core, 'why?');

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], 'Because ADR 0001 says so.');
    final reflect = server.received.singleWhere((r) => r.path == '$_bankPath/reflect');
    expect(jsonDecode(reflect.body), containsPair('query', 'why JSON strings?'));
  });

  test('with the server down the turn continues and a status item shows the failure', () async {
    final server = await FakeHttp.start();
    final config = selfHosted(server, {'apiUrl': 'http://127.0.0.1:1'});
    final h = Harness.create()
      ..script([
        {'text': 'Still here.'},
      ]);
    final core = await h.core(env: hindsightHome(h, config));

    final seen = await prompt(core, 'hello');

    expect(seen.last, containsPair('text', 'Still here.'));
    expect(seen.where((m) => m['type'] == 'error'), isEmpty);
    expect((core.info['status'] as Map)['hindsight'], contains('failed'));
  });

  test('without a Hindsight config the extension stays silent and sends nothing', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final core = await h.core(env: {'HOME': '${h.root.path}/nohome'});

    final seen = await prompt(core, 'hello');

    expect(seen.where((m) => m['type'] == 'status' || m['type'] == 'error'), isEmpty);
    expect(core.info['status'], isEmpty);
  });

  group('daemon', daemonTests, skip: Platform.isWindows ? 'the fake uvx is a shell script' : null);
}

/// Daemon mode on the port of [server], with a fake `uvx` on PATH that logs
/// its arguments to `uvx.log` (no `uvx` with [withUvx] false).
Map<String, String> daemonHome(Harness h, FakeHttp server, {bool withUvx = true}) {
  final bin = Directory('${h.root.path}/bin')..createSync();
  if (withUvx) {
    final uvx = File('${bin.path}/uvx')..writeAsStringSync('#!/bin/sh\necho "\$@" >> "${h.root.path}/uvx.log"\n');
    Process.runSync('chmod', ['+x', uvx.path]);
  }
  final port = Uri.parse(server.url).port;
  return {
    ...hindsightHome(h, {'serverMode': 'daemon', 'apiPort': port}),
    'PATH': bin.path,
  };
}

void daemonTests() {
  test('daemon mode with a healthy daemon: no start', () async {
    final server = await FakeHttp.start({
      '/health': answer({'status': 'healthy'}),
    });
    final h = Harness.create();

    await h.core(env: daemonHome(h, server));

    expect(server.received.map((r) => r.path), contains('/health'));
    expect(File('${h.root.path}/uvx.log').existsSync(), isFalse);
  });

  test('daemon mode with no daemon: uvx starts it once, then den waits for health', () async {
    final server = await FakeHttp.start({'/health': answer('down', status: 503)});
    final h = Harness.create();
    final log = File('${h.root.path}/uvx.log');
    // The fake daemon is up once the fake uvx ran.
    final watch = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (log.existsSync()) server.routes['/health'] = answer({'status': 'healthy'});
    });
    addTearDown(watch.cancel);

    final core = await h.core(env: daemonHome(h, server));

    expect(log.readAsLinesSync(), ['hindsight-embed@latest daemon --profile coding-agent start']);
    expect(server.received.last.path, '/health');
    expect(core.info['status'], isEmpty);
  });

  test('daemon mode without uvx: a status item says so and the session continues without memory', () async {
    final server = await FakeHttp.start({'/health': answer('down', status: 503)});
    final h = Harness.create()
      ..script([
        {'text': 'Still here.'},
      ]);
    final core = await h.core(env: daemonHome(h, server, withUvx: false));

    final seen = await prompt(core, 'hello');

    expect(seen.last, containsPair('text', 'Still here.'));
    expect((core.info['status'] as Map)['hindsight'], contains('uvx'));
    expect(server.received.map((r) => r.path), ['/health']);
  });
}
