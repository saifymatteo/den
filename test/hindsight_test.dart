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
}
