import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:den/den.dart';

import 'support/fake_openai.dart';
import 'support/fake_upstream.dart';
import 'support/harness.dart';
import 'support/long_session.dart';

const _fixtures = 'test/fixtures/claude-code';

/// The fake `claude` (test/support/fake_claude.dart), compiled once.
late String _fakeExe;

/// A copy of the fake `claude` in [h] that replays [fixtures], one per call.
/// Returns the file where the fake records each call.
File _fakeClaude(
  Harness h,
  List<String> fixtures, {
  bool overage = false,
  int requests = 0,
  String body = 'request.json',
  List<String>? bodies,
  Map<String, Object?> extra = const {},
}) {
  final exe = '${h.root.path}/claude${Platform.isWindows ? '.exe' : ''}';
  File(_fakeExe).copySync(exe);
  File('$exe.json').writeAsStringSync(
    jsonEncode({
      'fixtures': [for (final f in fixtures) File(f.contains('/') ? f : '$_fixtures/$f').absolute.path],
      'overage': overage,
      'body': File(body.contains('/') ? body : '$_fixtures/$body').absolute.path,
      'requests': requests,
      ...extra,
      if (bodies != null)
        'bodies': [for (final b in bodies) File(File(b).isAbsolute ? b : '$_fixtures/$b').absolute.path],
    }),
  );
  h.vars['DEN_CLAUDE_BIN'] = exe;
  return File('$exe.calls.jsonl');
}

List<Map<String, Object?>> _calls(File log) => [
  for (final line in log.readAsLinesSync()) jsonDecode(line) as Map<String, Object?>,
];

List<Object?> _stdinFixture(String name) => [
  for (final line in File('$_fixtures/$name').readAsLinesSync()) jsonDecode(line),
];

/// The stdin lines without their `uuid` stamp (a random value for each line).
List<Object?> _unstamped(Iterable<Object?> lines) => [
  for (final l in lines) {...(l as Map)}..remove('uuid'),
];

/// Writes a session log in [h] from [entries] (`(type, data)`) and returns its id, for `--resume`.
String _session(Harness h, List<(String, Map<String, Object?>)> entries) {
  const id = '2026-12-12T00-00-00-000Z-test';
  final lines = <String>[];
  String? parent;
  for (final (i, e) in [
    ('session_start', <String, Object?>{'cwd': h.workDir, 'provider': 'claude-code'}),
    ...entries,
  ].indexed) {
    final entry = {'id': 'e$i', 'parent': parent, 'type': e.$1, 'ts': '2026-12-12T00:00:00.000Z', 'data': e.$2};
    lines.add(jsonEncode(entry));
    parent = 'e$i';
  }
  Directory('${h.dataDir}/sessions').createSync(recursive: true);
  File('${h.dataDir}/sessions/$id.jsonl').writeAsStringSync('${lines.join('\n')}\n');
  return id;
}

/// A copy of `plain.jsonl` in [h] with [k] zero-turn results before the reply, as `claude` answers a
/// replayed history of [k] user lines.
String _plainAfterZeroTurns(Harness h, int k) {
  final tool = File('$_fixtures/tool_result.jsonl').readAsLinesSync();
  final plain = File('$_fixtures/plain.jsonl').readAsLinesSync();
  final zero = tool.sublist(4, 6); // system init, the zero-turn result
  final start = plain.indexWhere((l) => l.contains('"type":"stream_event"'));
  final path = '${h.root.path}/zero$k.jsonl';
  File(path).writeAsStringSync(
    '${[...plain.sublist(0, start - 2), for (var i = 0; i < k; i++) ...zero, ...plain.sublist(start - 2)].join('\n')}\n',
  );
  return path;
}

/// The log entries of a reply that calls the read tool, and its result.
List<(String, Map<String, Object?>)> _toolRound(int n, {String text = ''}) => [
  ('assistant', {'text': text, 'stop_reason': 'tool_use', 'usage': <String, Object?>{}}),
  (
    'tool_call',
    {
      'id': 'toolu_$n',
      'name': 'read',
      'input': {'path': 'n$n.txt'},
    },
  ),
  ('tool_result', {'id': 'toolu_$n', 'content': 'word$n', 'is_error': false}),
];

void main() {
  setUpAll(() async {
    final dir = Directory.systemTemp.createTempSync('den_fake_claude_');
    _fakeExe = '${dir.path}/claude${Platform.isWindows ? '.exe' : ''}';
    final built = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'exe',
      'test/support/fake_claude.dart',
      '-o',
      _fakeExe,
    ]);
    if (built.exitCode != 0) throw StateError('cannot compile the fake claude: ${built.stderr}');
    addTearDown(() => deleteTemp(dir));
  });

  test('a plain reply streams through den with the model flag and the window of the model', () async {
    final h = Harness.create(context: false);
    final calls = _fakeClaude(h, ['plain.jsonl']);

    final (code, out, err) = await h.cli([
      '--provider',
      'claude-code',
      '--model',
      'haiku',
      '--meter',
      '-p',
      'Say hi in two words.',
    ]);

    expect(code, 0, reason: err);
    expect(out, 'Hello there!\n');
    expect(err, 'den: claude-usage: Claude 5h 0% · 7d 0%\nmeter: 965 / 1000000 tokens\n');
    final call = _calls(calls).single;
    final args = call['args'] as List;
    expect(args.sublist(0, 3), ['-p', '--model', 'haiku']);
    expect(args, containsAllInOrder(['--max-turns', '1', '--permission-mode', 'dontAsk']));
    expect(call['env'], containsPair('CLAUDE_CODE_DISABLE_AUTO_MEMORY', '1'));
    expect((call['env'] as Map).containsKey('ANTHROPIC_API_KEY'), isFalse);
    final history = (call['stdin'] as List).where(
      (l) => (l as Map)['type'] != 'control_request' && l['type'] != 'control_response',
    );
    expect(_unstamped(history), _stdinFixture('plain.stdin.jsonl'));
    final usage = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(usage['usage'], {'input': 2, 'output': 7, 'cache_read': 956, 'cache_write': 0});
  });

  test('the Claude usage shows while claude-code is the provider', () async {
    final h = Harness.create(context: false);
    _fakeClaude(h, ['plain.jsonl']);
    final core = await h.core(provider: 'claude-code');
    final usage = core.messages.where((m) => m['type'] == 'status' && m['id'] == 'claude-usage');
    final shown = usage.first;

    core.send({'type': 'prompt', 'text': 'Say hi in two words.'});

    expect(await shown, {
      'type': 'status',
      'id': 'claude-usage',
      'text': 'Claude 5h 0% · 7d 0%',
      'position': 'left',
      'color': '#f472b6',
    });
    Map<Object?, Object?> widget() => (core.info['widgets'] as Map)['claude-code/usage'] as Map;
    expect(widget(), {
      'title': 'Claude usage',
      'summary': 'Claude 5h 0% 7d 0%',
      'color': '#f472b6',
      'replaces': 'claude-usage',
      'rows': [
        for (final window in ['5h', '7d'])
          {
            'label': window,
            'values': [
              {'text': '0%'},
            ],
          },
      ],
    });
    final cleared = usage.first;
    core.send({'type': 'model', 'provider': 'echo'});
    expect((await cleared)['text'], isNull);
    expect(core.info['status'], isEmpty);
    expect(widget()['rows'], isEmpty);

    final back = usage.first;
    core.send({'type': 'model', 'provider': 'claude-code'});
    expect((await back)['text'], 'Claude 5h 0% · 7d 0%');
  });

  test('the Claude usage shows the time to each reset; it turns orange at 75% and red at 90% (#67)', () async {
    // 30 s of slack, so a slow run still rounds up to the same minute.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 30;
    for (final (used, color) in [('0.8', '#ff9f43'), ('0.9', '#ff5d73')]) {
      final h = Harness.create(context: false);
      final reply = File('${h.root.path}/usage.jsonl')
        ..writeAsStringSync(
          File('$_fixtures/plain.jsonl')
              .readAsStringSync()
              .replaceAll(
                '"utilization":0.23,"resetsAt":1797007800',
                '"utilization":$used,"resetsAt":${now + 2 * 3600 + 300}',
              )
              .replaceAll('"resetsAt":1797350400', '"resetsAt":${now + 3 * 86400 + 4 * 3600}'),
        );
      _fakeClaude(h, [reply.path.replaceAll(r'\', '/')]);
      final core = await h.core(provider: 'claude-code');
      final shown = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'claude-usage');

      core.send({'type': 'prompt', 'text': 'Say hi in two words.'});

      final percent = (double.parse(used) * 100).round();
      expect(await shown, containsPair('text', 'Claude 5h $percent% ↻2h06m · 7d 27% ↻3d4h'));
      expect((core.info['status_colors'] as Map)['claude-usage'], color);
    }
  });

  test('a session switches from claude-code to an endpoint and continues there', () async {
    final h = Harness.create(context: false)..file('notes.txt', 'The secret word is PAPAYA.');
    _fakeClaude(h, ['tool_call.jsonl', 'tool_result.jsonl']);
    final up = await FakeOpenAI.start([
      ChatReply([textChunk('Still PAPAYA.'), finishChunk('stop')]),
    ]);
    providersFile(h, {
      'local': {
        'api': 'openai-completions',
        'baseUrl': up.url,
        'apiKey': r'$LOCAL_KEY',
        'models': [
          {'id': 'm1'},
        ],
      },
    });
    final core = await h.core(provider: 'claude-code');
    Future<String?> ask(String text) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': text});
      return (await end)['text'] as String?;
    }

    expect(await ask('Use the read tool on notes.txt, then tell me what it says.'), contains('PAPAYA'));
    core.send({'type': 'model', 'provider': 'local', 'model': 'm1'});

    expect(await ask('And now?'), 'Still PAPAYA.');
    final messages = (up.chats.single.body as Map)['messages'] as List;
    expect(messages.map((m) => (m as Map)['role']), ['system', 'user', 'assistant', 'tool', 'assistant', 'user']);
    expect((messages[3] as Map)['content'], 'The secret word is PAPAYA.');
    expect(h.entries.last['type'], 'assistant');
  });

  test('a .cmd shim of claude launches through cmd.exe with its arguments intact', () async {
    final h = Harness.create(context: false);
    final calls = _fakeClaude(h, ['plain.jsonl']);
    // Dart quotes an argument with a space, so the shim and the files of den may be in such a directory.
    final dir = Directory('${h.root.path}/with space')..createSync();
    final shim = '${dir.path}/claude-shim.cmd';
    File(shim).writeAsStringSync('@"%~dp0..\\claude.exe" %*\r\n');
    h.vars['DEN_CLAUDE_BIN'] = shim;
    h.vars['TMPDIR'] = dir.path;

    final (code, out, err) = await h.cli(['--provider', 'claude-code', '--model', 'haiku', '-p', 'Say hi.']);

    expect(code, 0, reason: err);
    expect(out, 'Hello there!\n');
    final args = _calls(calls).single['args'] as List;
    expect(args.sublist(0, 3), ['-p', '--model', 'haiku']);
    // The empty value and the JSON with quotes are the arguments cmd.exe is most likely to change.
    expect(args[args.indexOf('--tools') + 1], '');
    expect(args[args.indexOf('--mcp-config') + 1], '{"mcpServers":{"den":{"type":"sdk","name":"den"}}}');
    expect(_calls(calls).single['settings'], contains('CLAUDE_CODE_EXTRA_BODY'));
  }, skip: Platform.isWindows ? null : 'Windows only (cmd.exe)');

  test('a .cmd shim in a path that cmd.exe would run as a command is refused (#24)', () async {
    final h = Harness.create(context: false);
    final calls = _fakeClaude(h, ['plain.jsonl']);
    final dir = Directory('${h.root.path}/a&b')..createSync();
    final shim = '${dir.path}/claude-shim.cmd';
    File(shim).writeAsStringSync('@"%~dp0..\\claude.exe" %*\r\n');
    h.vars['DEN_CLAUDE_BIN'] = shim;

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'Say hi.']);

    expect(code, 1);
    expect(err, contains('safely: cmd.exe gives the characters'));
    expect(calls.existsSync(), isFalse);
  }, skip: Platform.isWindows ? null : 'Windows only (cmd.exe)');

  test('a tool round trip: den runs the refused tool call and replays the history with zero turns', () async {
    final h = Harness.create(context: false)..file('notes.txt', 'The secret word is PAPAYA.');
    final calls = _fakeClaude(h, ['tool_call.jsonl', 'tool_result.jsonl']);

    final (code, out, err) = await h.cli([
      '--provider',
      'claude-code',
      '-p',
      'Use the read tool on notes.txt, then tell me what it says.',
    ]);

    expect(code, 0, reason: err);
    expect(out, contains('PAPAYA'));
    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result, {
      'id': 'toolu_01K2M3XjQMacaWHUdYmwL3LN',
      'content': 'The secret word is PAPAYA.',
      'is_error': false,
    });
    final second = _calls(calls)[1]['stdin'] as List;
    final mcp = second.where((l) => (l as Map)['type'] == 'control_response').map((l) => (l as Map)['response']);
    final tools = mcp.map((r) => (r as Map)['response']['mcp_response']['result']?['tools']).whereType<List>();
    expect(tools.single.map((t) => t['name']), containsAll(['read', 'bash']));
    final history = second.where((l) => (l as Map)['type'] == 'user' || l['type'] == 'assistant').toList();
    // The relay owns the breakpoints (#31): no stdin line carries one.
    expect(_unstamped(history), _stdinFixture('tool_result.stdin.jsonl'));
  });

  test('a logged-out claude stops with the login hint', () async {
    final h = Harness.create(context: false);
    _fakeClaude(h, ['logged_out.jsonl']);

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('Run `claude auth login`'));
  });

  test('output of claude in an error is short and names no account (#24)', () async {
    final noise = [
      'far away ${'x' * 1000}',
      'user: someone@example.com',
      '{"Organization_id": "org-id-1"',
      'socket hang up',
    ].join('\n');
    final h = Harness.create(context: false);
    _fakeClaude(h, ['plain.jsonl'], extra: {'dieWith': noise});

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('claude exited with code 3 before its reply: ...'));
    expect(err, contains('socket hang up'));
    expect(err.length, lessThan(700));
    for (final text in [err, h.logFile.readAsStringSync()]) {
      expect(text, isNot(anyOf(contains('example.com'), contains('org-id-1'), contains('far away'))));
    }

    // The login check quotes the output too.
    final check = Harness.create(context: false);
    _fakeClaude(check, ['plain.jsonl'], extra: {'auth': noise, 'authExit': 1});
    final (_, _, failed) = await check.cli(['--provider', 'claude-code', '-p', 'hi']);
    expect(failed, contains('socket hang up'));
    expect(failed, isNot(anyOf(contains('example.com'), contains('org-id-1'), contains('far away'))));
  });

  test('overage billing in a rate limit event is an error', () async {
    final h = Harness.create(context: false);
    _fakeClaude(h, ['plain.jsonl'], overage: true);

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'Say hi in two words.']);

    expect(code, 1);
    expect(err, contains('overage'));
  });

  group('after overage billing', () {
    /// The error of a prompt, or null.
    Future<String?> ask(Core core, String text) async {
      String? error;
      final end = core.messages.firstWhere((m) {
        if (m['type'] == 'error') error = m['message'] as String;
        return m['type'] == 'turn_end';
      });
      core.send({'type': 'prompt', 'text': text});
      await end;
      return error;
    }

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    test('den sends nothing until the limit resets (#24)', () async {
      final h = Harness.create(context: false);
      // 30 s of slack, so a slow run still rounds up to the same minute.
      final calls = _fakeClaude(
        h,
        ['plain.jsonl', 'plain.jsonl'],
        overage: true,
        extra: {'resetsAt': now + 2 * 3600 + 330},
      );
      final core = await h.core(provider: 'claude-code');

      expect(await ask(core, 'one'), contains('overage'));
      final refused = await ask(core, 'two');

      expect(refused, contains('Wait for the limit to reset in 2h06m'));
      expect(refused, contains('/model'));
      expect(refused, contains('DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1'));
      expect(_calls(calls), hasLength(1));
    });

    test('without a reset time den sends nothing until /reload (#24)', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', 'plain.jsonl'], overage: true, extra: {'resetsAt': null});
      final core = await h.core(provider: 'claude-code');

      await ask(core, 'one');
      expect(await ask(core, 'two'), contains('then run /reload'));
      expect(_calls(calls), hasLength(1));

      final reloaded = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'reload', 'args': ''});
      await reloaded;
      await ask(core, 'three');
      expect(_calls(calls), hasLength(2));
    });

    test('a reset time that passed stops nothing (#24)', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', 'plain.jsonl'], overage: true, extra: {'resetsAt': now - 60});
      final core = await h.core(provider: 'claude-code');

      await ask(core, 'one');
      await ask(core, 'two');

      expect(_calls(calls), hasLength(2));
    });
  });

  test('a missing claude executable says to install Claude Code', () async {
    final h = Harness.create(context: false);
    h.vars['DEN_CLAUDE_BIN'] = '${h.root.path}/no-claude';

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('Claude Code is not installed'));
  });

  test('a billing switch in the environment stops the provider before it starts claude', () async {
    final h = Harness.create(context: false);
    final calls = _fakeClaude(h, ['plain.jsonl']);
    h.vars['ANTHROPIC_BASE_URL'] = 'http://localhost:1';

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('ANTHROPIC_BASE_URL is set'));
    expect(calls.existsSync(), isFalse);
  });

  test(
    'the system prompt and the settings of claude are private files that den deletes when it closes (#24)',
    () async {
      final h = Harness.create();
      h.file('AGENTS.md', 'Private rule.');
      final calls = _fakeClaude(h, ['plain.jsonl']);
      final core = await h.core(provider: 'claude-code');
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': 'Say hi in two words.'});
      await end;

      // The process is still warm and may read its files.
      final args = _calls(calls).single['args'] as List;
      final [prompt, settings] = [
        for (final flag in ['--system-prompt-file', '--settings']) File(args[args.indexOf(flag) + 1] as String),
      ];
      expect(prompt.readAsStringSync(), contains('Private rule.'));
      expect(settings.readAsStringSync(), contains('CLAUDE_CODE_EXTRA_BODY'));
      for (final file in [prompt, settings]) {
        if (!Platform.isWindows) expect(file.parent.statSync().modeString(), 'rwx------');
      }
      await core.close();
      expect([prompt.existsSync(), settings.existsSync()], [false, false]);
    },
  );

  group('relay', () {
    const secret = 'sk-ant-fake-secret-value';
    const keySecret = 'fake-api-key-value';
    String fx(String f) => '$_fixtures/$f';

    Future<(Harness, FakeUpstream, File)> setup(
      List<UpstreamReply> replies,
      List<String> fixtures, {
      int requests = 1,
      bool overage = false,
      String body = 'request.json',
      List<String>? bodies,
    }) async {
      final h = Harness.create(context: false);
      final up = await FakeUpstream.start(replies);
      final calls = _fakeClaude(h, fixtures, requests: requests, overage: overage, body: body, bodies: bodies);
      h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
      return (h, up, calls);
    }

    test('a plain reply, a tool call and its follow-up give the same den events through the relay', () async {
      final (h, up, calls) = await setup(
        [UpstreamReply(fixture: fx('tool_call.jsonl')), UpstreamReply(fixture: fx('tool_result.jsonl'))],
        ['tool_call.jsonl', 'tool_result.jsonl'],
        bodies: ['relay_snap1.request.json', 'relay_snap2.request.json'],
      );
      h.file('notes.txt', 'The secret word is PAPAYA.');

      final (code, out, err) = await h.cli([
        '--provider',
        'claude-code',
        '-p',
        'Use the read tool on notes.txt, then tell me what it says.',
      ]);

      expect(code, 0, reason: err);
      expect(out, contains('PAPAYA'));
      expect(up.received, hasLength(2));
      final call = _calls(calls).first;
      expect((call['env'] as Map)['ANTHROPIC_BASE_URL'], startsWith('http://127.0.0.1:'));
      expect((call['relay'] as List).single['status'], 200);
      final results = h.entries.where((e) => e['type'] == 'tool_result');
      expect((results.single['data'] as Map)['content'], 'The secret word is PAPAYA.');
      final usage = h.entries.where((e) => e['type'] == 'assistant').map((e) => (e['data'] as Map)['usage']);
      expect(usage.first, containsPair('output', greaterThan(0)));
    });

    test('a plain reply keeps its usage numbers and a thinking reply streams', () async {
      final (h, _, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
      final (code, out, err) = await h.cli(['--provider', 'claude-code', '--meter', '-p', 'Say hi in two words.']);
      expect(code, 0, reason: err);
      expect(out, 'Hello there!\n');
      expect(err, 'den: claude-usage: Claude 5h 0% · 7d 0%\nmeter: 965 / 1000000 tokens\n');
      final usage = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
      expect(usage['usage'], {'input': 2, 'output': 7, 'cache_read': 956, 'cache_write': 0});
    });

    test(
      'the forwarded body is the body Claude Code sent plus the final breakpoint, and headers are cleaned',
      () async {
        final (h, up, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
        final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'Say hi é é']);
        expect(code, 0, reason: err);
        final got = up.received.single;
        expect(
          utf8.decode(got.body),
          '{"model":"claude-haiku-5-5","max_tokens":64,"messages":[{"role":"user","content":[{"type":"text",'
          '"text":"Say hi é é","cache_control":{"type":"ephemeral","ttl":"1h"}}]}],"stream":true,'
          '"metadata":{"b":1,"a":[]}}',
        );
        expect(got.path, '/v1/messages');
        expect(got.headers['accept-encoding'], 'identity');
        expect(got.headers['authorization'], 'Bearer $secret');
        expect(got.headers['x-api-key'], keySecret);
        expect(got.headers['anthropic-version'], '2023-06-01');
      },
    );

    group('cache breakpoints', () {
      Future<void> expectRewrite(
        String name, {
        List<(String, Map<String, Object?>)> history = const [],
        String prompt = 'hi',
        int zero = 0,
      }) async {
        final (h, up, calls) = await setup(
          [UpstreamReply(fixture: fx('plain.jsonl'))],
          ['plain.jsonl'],
          body: 'relay_$name.request.json',
        );
        _fakeClaude(h, [_plainAfterZeroTurns(h, zero)], requests: 1, body: 'relay_$name.request.json');
        final resume = history.isEmpty ? <String>[] : ['--resume', _session(h, history)];
        final (code, _, err) = await h.cli(['--provider', 'claude-code', ...resume, '-p', prompt]);
        expect(code, 0, reason: err);
        final got = utf8.decode(up.received.single.body);
        expect(got, File('$_fixtures/relay_$name.expected.json').readAsStringSync());
        expect('"cache_control"'.allMatches(got).length, lessThanOrEqualTo(4));
        expect(File(calls.path).readAsStringSync(), isNot(contains('cache_control')));
      }

      test('a plain turn marks the system block and the final message (string content becomes a block)', () {
        return expectRewrite('plain');
      });

      test('a tool round marks only the final message', () {
        return expectRewrite(
          'tool',
          prompt: 'next',
          zero: 1,
          history: [
            ('user', {'text': 'go'}),
            ..._toolRound(1, text: 'ok'),
          ],
        );
      });

      test('the image of a tool result goes upstream as bytes, and never to Claude Code', () async {
        final (h, up, calls) = await setup(
          [UpstreamReply(fixture: fx('plain.jsonl'))],
          ['plain.jsonl'],
          body: 'relay_tool.request.json',
        );
        _fakeClaude(h, [_plainAfterZeroTurns(h, 1)], requests: 1, body: 'relay_tool.request.json');
        final id = '${'a' * 64}.png';
        Directory('${h.dataDir}/images').createSync(recursive: true);
        File('${h.dataDir}/images/$id').writeAsBytesSync([1, 2, 3]);
        final [reply, call, (type, result)] = _toolRound(1, text: 'ok');
        final session = _session(h, [
          ('user', {'text': 'go'}),
          reply,
          call,
          (
            type,
            {
              ...result,
              'images': [
                {'id': id, 'media_type': 'image/png'},
              ],
            },
          ),
        ]);

        final (code, _, err) = await h.cli(['--provider', 'claude-code', '--resume', session, '-p', 'next']);

        expect(code, 0, reason: err);
        final messages = (jsonDecode(utf8.decode(up.received.single.body)) as Map)['messages'] as List;
        final sent = ((messages.last as Map)['content'] as List).first as Map;
        expect(sent['content'], [
          {'type': 'text', 'text': 'word1'},
          {
            'type': 'image',
            'source': {
              'type': 'base64',
              'media_type': 'image/png',
              'data': base64.encode([1, 2, 3]),
            },
          },
        ]);
        expect(File(calls.path).readAsStringSync(), isNot(contains('den-image')));
      });

      test('a replay with 3+ user messages marks the previous user message and the final one', () {
        return expectRewrite(
          'replay',
          prompt: 'next',
          zero: 3,
          history: [
            ('user', {'text': 'go'}),
            for (final n in [1, 2, 3]) ..._toolRound(n),
          ],
        );
      });

      test('two runs forward identical bytes', () async {
        final bodies = <String>[];
        for (var i = 0; i < 2; i++) {
          final (h, up, _) = await setup(
            [UpstreamReply(fixture: fx('plain.jsonl'))],
            ['plain.jsonl'],
            body: 'relay_replay.request.json',
          );
          _fakeClaude(h, [_plainAfterZeroTurns(h, 3)], requests: 1, body: 'relay_replay.request.json');
          await h.cli([
            '--provider',
            'claude-code',
            '--resume',
            _session(h, [
              ('user', {'text': 'go'}),
              for (final n in [1, 2, 3]) ..._toolRound(n),
            ]),
            '-p',
            'next',
          ]);
          bodies.add(utf8.decode(up.received.single.body));
        }
        expect(bodies[0], bodies[1]);
      });

      test('a 4 MB body is rewritten within the Lua budget', () async {
        final big = Directory.systemTemp.createTempSync('den_big_');
        addTearDown(() => deleteTemp(big));
        final text = 'x' * 20000;
        final messages = [
          for (var i = 0; i < 100; i++) ...[
            {
              'role': 'user',
              'content': [
                {'type': 'text', 'text': '$i $text'},
              ],
            },
            {
              'role': 'assistant',
              'content': [
                {'type': 'text', 'text': text},
              ],
            },
          ],
          {'role': 'user', 'content': 'last'},
        ];
        final file = File('${big.path}/big.json')
          ..writeAsStringSync(
            jsonEncode({
              'model': 'm',
              'system': [
                {'type': 'text', 'text': 's'},
              ],
              'messages': messages,
            }),
          );
        expect(file.lengthSync(), greaterThan(4000000));
        final (h, up, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl'], body: file.path);
        final watch = Stopwatch()..start();
        _fakeClaude(h, [_plainAfterZeroTurns(h, 100)], requests: 1, body: file.path);
        final session = _session(h, [
          for (var i = 0; i < 100; i++) ...[
            ('user', {'text': '$i $text'}),
            ('assistant', {'text': text, 'stop_reason': 'end_turn', 'usage': <String, Object?>{}}),
          ],
        ]);
        final (code, _, err) = await h.cli(['--provider', 'claude-code', '--resume', session, '-p', 'last']);
        print('4 MB relay turn: ${watch.elapsedMilliseconds} ms');
        expect(code, 0, reason: err);
        final sent = jsonDecode(utf8.decode(up.received.single.body)) as Map;
        expect(utf8.decode(up.received.single.body).split('cache_control').length - 1, 3);
        final last = (sent['messages'] as List).last as Map;
        expect(last['content'], [
          {
            'type': 'text',
            'text': 'last',
            'cache_control': {'type': 'ephemeral', 'ttl': '1h'},
          },
        ]);
      });
    });

    group('user content and native system messages', () {
      const prompt = 'Use the read tool on notes.txt, then tell me what it says.';

      test('reminders are dropped from the first message and from a tool result; the system messages stay', () async {
        final (h, up, _) = await setup(
          [UpstreamReply(fixture: fx('tool_call.jsonl')), UpstreamReply(fixture: fx('tool_result.jsonl'))],
          ['tool_call.jsonl', 'tool_result.jsonl'],
          bodies: ['relay_snap1.request.json', 'relay_snap2.request.json'],
        );
        h.file('notes.txt', 'The secret word is PAPAYA.');
        final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', prompt]);
        expect(code, 0, reason: err);
        expect(up.received, hasLength(2));
        for (final (i, name) in ['snap1', 'snap2'].indexed) {
          final got = utf8.decode(up.received[i].body);
          expect(got, File('$_fixtures/relay_$name.expected.json').readAsStringSync(), reason: name);
          expect(got, isNot(contains('system-reminder')));
          expect(got, isNot(contains('example.com')));
          expect('"cache_control"'.allMatches(got).length, lessThanOrEqualTo(4));
        }
      });

      test('a request with one user message more than den history fails and sends nothing', () async {
        final (h, up, _) = await setup(
          [UpstreamReply(fixture: fx('plain.jsonl'))],
          ['plain.jsonl'],
          body: 'relay_extra_user.request.json',
        );
        final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'go']);
        expect(code, 1);
        expect(err, contains('Claude Code request has 2 user messages where den'));
        expect(err, contains('has 1'));
        expect(up.received, isEmpty);
      });
    });

    test('a second request in the turn gets 400 and does not reach the upstream', () async {
      final (h, up, calls) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl'], requests: 2);
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 0, reason: err);
      expect(up.received, hasLength(1));
      final relay = _calls(calls).single['relay'] as List;
      expect([for (final r in relay) r['status']], [200, 400]);
    });

    test('upstream 529, a cut stream and a refused connection each have their own error', () async {
      final (h1, _, _) = await setup(
        [
          const UpstreamReply(
            status: 529,
            body: '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}',
          ),
        ],
        ['plain.jsonl'],
      );
      final (c1, _, e1) = await h1.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c1, 1);
      expect(e1, contains('upstream server error'));
      expect(e1, contains('529'));
      expect(e1, contains('Overloaded'));

      final (h2, _, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'), cut: true)], ['plain.jsonl']);
      final (c2, _, e2) = await h2.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c2, 1);
      expect(e2, contains('stream ended before message_stop'));

      final (h3, _, _) = await setup([], ['plain.jsonl']);
      h3.vars['DEN_CLAUDE_UPSTREAM'] = await FakeUpstream.refused();
      final (c3, _, e3) = await h3.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c3, 1);
      expect(e3, contains('connection lost before a response'));

      for (final e in [e1, e2, e3]) {
        expect(e, isNot(contains(secret)));
        expect(e, isNot(contains(keySecret)));
      }
    });

    test('an error event inside a 200 stream is an error', () async {
      final h = Harness.create(context: false);
      final up = await FakeUpstream.start([
        const UpstreamReply(
          body:
              'event: message_start\ndata: {"type":"message_start","message":{"role":"assistant","content":[],"usage":{"input_tokens":1,"output_tokens":1}}}\n\n'
              'event: error\ndata: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}\n\n',
        ),
      ]);
      _fakeClaude(h, ['plain.jsonl'], requests: 1);
      h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('overloaded_error: Overloaded'));
    });

    test('no auth header value reaches the event log, stderr or output', () async {
      final (h, _, _) = await setup(
        [
          const UpstreamReply(
            status: 401,
            body: '{"type":"error","error":{"type":"authentication_error","message":"bad key"}}',
          ),
        ],
        ['plain.jsonl'],
      );
      final (code, out, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      final all = '$out$err${h.logFile.readAsStringSync()}';
      expect(all, isNot(contains(secret)));
      expect(all, isNot(contains(keySecret)));
      expect(all, isNot(contains('2023-06-01')));
      final (h2, _, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
      final (c2, o2, e2) = await h2.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c2, 0);
      final all2 = '$o2$e2${h2.logFile.readAsStringSync()}';
      expect(all2, isNot(contains(secret)));
      expect(all2, isNot(contains(keySecret)));
    });

    test('billing: a foundry key is refused, a switch set to 0 is accepted', () async {
      final (h, _, calls) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
      h.vars['ANTHROPIC_FOUNDRY_API_KEY'] = 'x';
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('ANTHROPIC_FOUNDRY_API_KEY is set'));
      expect(calls.existsSync(), isFalse);

      h.vars.remove('ANTHROPIC_FOUNDRY_API_KEY');
      h.vars['CLAUDE_CODE_USE_BEDROCK'] = '0';
      final (c2, _, e2) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c2, 0, reason: e2);
      h.vars['CLAUDE_CODE_USE_VERTEX'] = 'true';
      final (c3, _, e3) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c3, 1);
      expect(e3, contains('CLAUDE_CODE_USE_VERTEX is set'));
    });

    test('billing: overage stops unless DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1', () async {
      final (h, _, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl'], overage: true);
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('overage'));

      final (h2, _, _) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl'], overage: true);
      h2.vars['DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS'] = '1';
      final (c2, out, e2) = await h2.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(c2, 0, reason: e2);
      expect(out, 'Hello there!\n');
    });

    test('billing: a usage credits rejection becomes a billing error', () async {
      final (h, _, _) = await setup(
        [
          const UpstreamReply(
            status: 400,
            body:
                '{"type":"error","error":{"type":"invalid_request_error","message":"Third-party apps now draw from your extra usage."}}',
          ),
        ],
        ['plain.jsonl'],
      );
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('Claude Code billing'));
      expect(err, contains('DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS'));
    });

    test('env flags are set and an inherited extra body is removed', () async {
      final (h, _, calls) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
      h.vars['CLAUDE_CODE_EXTRA_BODY'] = '{"a":1}';
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 0, reason: err);
      final env = _calls(calls).single['env'] as Map;
      expect(env, containsPair('DISABLE_AUTOUPDATER', '1'));
      expect(env, containsPair('DISABLE_FEEDBACK_COMMAND', '1'));
      expect(env, containsPair('CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL', '1'));
      expect(env, containsPair('CLAUDE_CODE_DISABLE_FILE_MENTIONS', '1'));
      expect(env, containsPair('DISABLE_COMPACT', '1'));
      expect(env, containsPair('CLAUDE_CODE_TOTAL_TOKENS_REMINDER', 'off'));
      expect(env, containsPair('DISABLE_ERROR_REPORTING', '1'));
      expect(env, containsPair('CLAUDE_CODE_ENTRYPOINT', 'den'));
      expect(env.containsKey('CLAUDE_CODE_EXTRA_BODY'), isFalse);
    });

    test('DEN_CLAUDE_UPSTREAM must be https or loopback http without user or query', () async {
      for (final bad in ['http://example.com', 'https://u:p@example.com', 'https://example.com/?a=1', 'ftp://x']) {
        final h = Harness.create(context: false);
        final calls = _fakeClaude(h, ['plain.jsonl']);
        h.vars['DEN_CLAUDE_UPSTREAM'] = bad;
        final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
        expect(code, 1, reason: bad);
        expect(err, contains('DEN_CLAUDE_UPSTREAM'), reason: bad);
        expect(calls.existsSync(), isFalse);
      }
    });

    test('THIRD_PARTY.md and the copyright line exist', () {
      expect(File('THIRD_PARTY.md').readAsStringSync(), contains('Copyright (c) 2026 Armin Ronacher'));
      expect(
        File('extensions/claude-code/init.lua').readAsLinesSync().first,
        '-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.',
      );
    });
  });

  group('process reuse', () {
    var closed = <Core>{};
    Future<Core> start(
      Harness h, {
      List<String> extensions = const [],
      Map<String, String> env = const {},
      String? model,
    }) async {
      final core = await Core.start(
        CoreOptions(
          dataDir: h.dataDir,
          cwd: h.workDir,
          provider: 'claude-code',
          model: model,
          extensionDirs: extensions,
          env: {...h.env, ...env},
        ),
      );
      addTearDown(() => closed.add(core) ? core.close() : null);
      return core;
    }

    Future<void> ask(Core core, String text) async {
      final seen = <Map<String, Object?>>[];
      final done = core.messages.firstWhere((m) {
        seen.add(m);
        return m['type'] == 'turn_end';
      });
      core.send({'type': 'prompt', 'text': text});
      await done;
      expect(seen.where((m) => m['type'] == 'error'), isEmpty, reason: '$seen');
    }

    List<int> pids(File calls) {
      final f = File(calls.path.replaceFirst('.calls.jsonl', '.pids'));
      return f.existsSync() ? [for (final l in f.readAsLinesSync()) int.parse(l)] : [];
    }

    /// The stdin lines of type [type] that the process [pid] received.
    List<Map<String, Object?>> lines(File calls, int pid, [String type = 'user']) {
      final f = File(calls.path.replaceFirst('.calls.jsonl', '.spawn.$pid.json'));
      final stdin = (jsonDecode(f.readAsStringSync()) as Map)['stdin'] as List;
      return [
        for (final l in stdin)
          if ((l as Map)['type'] == type) l.cast<String, Object?>(),
      ];
    }

    bool alive(int pid) {
      if (Platform.isWindows) {
        return (Process.runSync('tasklist', ['/FI', 'PID eq $pid']).stdout as String).contains('$pid');
      }
      return Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
    }

    Future<void> gone(int pid) async {
      for (var i = 0; i < 150 && alive(pid); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(alive(pid), isFalse, reason: 'claude $pid still runs');
    }

    List<String> plain(int n) => List.filled(n, 'plain.jsonl');

    test('3 linear prompts spawn one claude, and prompts 2 and 3 write only their user line', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, plain(3));
      final core = await start(h);

      for (final p in ['one', 'two', 'three']) {
        await ask(core, p);
      }

      final all = pids(calls);
      expect(all, hasLength(1));
      final users = lines(calls, all.single);
      expect([for (final u in users) (u['message'] as Map)['content'].first['text']], ['one', 'two', 'three']);
      expect(users.every((u) => u['shouldQuery'] == null), isTrue);
      expect(lines(calls, all.single, 'assistant'), isEmpty);
      // The model that answered is pinned, yet the launch keeps no --model (#61).
      expect(core.info['model'], 'claude-haiku-5-5');
      expect(_calls(calls).first['args'], isNot(contains('--model')));
      closed.add(core);
      await core.close();
      await gone(all.single);
    });

    test('a tool call closes the worker; the next call replays on a fresh process', () async {
      final h = Harness.create(context: false)..file('notes.txt', 'The secret word is PAPAYA.');
      final calls = _fakeClaude(h, ['tool_call.jsonl', 'tool_result.jsonl', 'plain.jsonl']);
      final core = await start(h);

      await ask(core, 'Use the read tool on notes.txt, then tell me what it says.');
      await ask(core, 'thanks');

      final all = pids(calls);
      expect(all, hasLength(2));
      await gone(all.first);
    });

    test('a changed system prompt starts a fresh process with a full replay', () async {
      final h = Harness.create(context: false);
      final ext = h.extension('ctx', '''
        local n = 0
        den.on("before_turn", function() n = n + 1; return "context " .. n end)
      ''');
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)]);
      final core = await start(h, extensions: [ext]);

      await ask(core, 'one');
      await ask(core, 'two');

      final all = pids(calls);
      expect(all, hasLength(2));
      await gone(all.first);
      expect(lines(calls, all.last), hasLength(2)); // the zero-turn replay of 'one', then 'two'
      expect(lines(calls, all.last, 'assistant'), hasLength(1));
    });

    test('a changed model starts a fresh process', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)]);
      final a = await start(h);
      await ask(a, 'one');
      await a.close();
      final b = await Core.start(
        CoreOptions(
          dataDir: h.dataDir,
          cwd: h.workDir,
          provider: 'claude-code',
          model: 'haiku',
          resume: h.logFile.uri.pathSegments.last.replaceAll('.jsonl', ''),
          env: h.env,
        ),
      );
      addTearDown(b.close);
      await ask(b, 'two');

      expect(pids(calls), hasLength(2));
    });

    test('a changed thinking level starts a fresh process', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)]);
      final core = await start(h);
      await ask(core, 'one');
      core.send({'type': 'level', 'level': 'high'});
      await ask(core, 'two');

      expect(pids(calls), hasLength(2));
    });

    test('each thinking level maps to its extra body; only off hides the thinking', () async {
      Map<String, Object?> body(String effort, {bool shown = true}) => {
        'thinking': {'type': 'adaptive', 'display': ?(shown ? 'summarized' : null)},
        'output_config': {'effort': effort},
      };
      final hidden = body('low', shown: false);
      final disabled = {
        'thinking': {'type': 'disabled'},
        'context_management': {'edits': <Object?>[]},
      };
      final expected = <String?, Map<String, Map<String, Object?>>>{
        null: {
          'off': hidden,
          'minimal': body('low'),
          'low': body('low'),
          'medium': body('low'),
          'high': body('high'),
          'xhigh': body('xhigh'),
        },
        'haiku': {
          for (final level in ['off', 'minimal', 'low', 'medium', 'high', 'xhigh']) level: disabled,
        },
      };
      for (final MapEntry(key: model, value: levels) in expected.entries) {
        for (final MapEntry(key: level, value: want) in levels.entries) {
          final h = Harness.create(context: false);
          final calls = _fakeClaude(h, ['plain.jsonl']);
          final core = await start(h, model: model);
          if (level != 'medium') core.send({'type': 'level', 'level': level});
          await ask(core, 'hi');

          final spawn = File(calls.path.replaceFirst('.calls.jsonl', '.spawn.${pids(calls).single}.json'));
          final argv = ((jsonDecode(spawn.readAsStringSync()) as Map)['args'] as List).cast<String>();
          final settings = jsonDecode(File(argv[argv.indexOf('--settings') + 1]).readAsStringSync()) as Map;
          final extra = jsonDecode((settings['env'] as Map)['CLAUDE_CODE_EXTRA_BODY'] as String) as Map;
          expect(extra..remove('tools'), want, reason: '$model $level');
        }
      }
    });

    test('/compact sends an empty tool list, not an object', () async {
      final h = Harness.create(context: false);
      final id = _session(h, [
        ('user', {'text': 'one'}),
        ('assistant', {'text': 'First.', 'stop_reason': 'end_turn', 'usage': <String, Object?>{}}),
        ('user', {'text': 'two'}),
        ('assistant', {'text': 'Second.', 'stop_reason': 'end_turn', 'usage': <String, Object?>{}}),
      ]);
      final calls = _fakeClaude(h, [_plainAfterZeroTurns(h, 1)]);
      final core = await h.core(provider: 'claude-code', resume: id);
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'compact', 'args': ''});
      await done;

      final spawn = File(calls.path.replaceFirst('.calls.jsonl', '.spawn.${pids(calls).single}.json'));
      final argv = ((jsonDecode(spawn.readAsStringSync()) as Map)['args'] as List).cast<String>();
      final settings = jsonDecode(File(argv[argv.indexOf('--settings') + 1]).readAsStringSync()) as Map;
      final extra = jsonDecode((settings['env'] as Map)['CLAUDE_CODE_EXTRA_BODY'] as String) as Map;
      expect(extra['tools'], <Object?>[]);
    });

    test('a worker older than the limit is replaced', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)]);
      final core = await start(h, env: {'DEN_CLAUDE_CODE_MAX_AGE_MS': '50'});

      await ask(core, 'one');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await ask(core, 'two');

      final all = pids(calls);
      expect(all, hasLength(2));
      await gone(all.first);
    });

    test('a claude that hangs is stopped after the idle limit, and the turn fails (#24)', () async {
      final h = Harness.create(context: false);
      _fakeClaude(h, plain(1), extra: {'hang': 1});
      final core = await start(h, env: {'DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS': '300'});
      final error = core.messages.firstWhere((m) => m['type'] == 'error');
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');

      core.send({'type': 'prompt', 'text': 'one'});

      expect((await error)['message'], contains('claude gave no output for'));
      await end;
    });

    test('a warm claude that hangs is replaced, and the prompt runs again (#24)', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)], extra: {'hang': 2});
      final core = await start(h, env: {'DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS': '2000'});

      await ask(core, 'one');
      await ask(core, 'two');

      final all = pids(calls);
      expect(all, hasLength(2));
      await gone(all.first);
    });

    test('the idle limit stops no claude that streams, and none that waits for a prompt (#24)', () async {
      const limit = 2000;
      Future<void> session({required int beats, required Duration pause}) async {
        final h = Harness.create(context: false);
        final calls = _fakeClaude(h, plain(2), extra: {'beats': beats});
        final core = await start(h, env: {'DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS': '$limit'});
        await ask(core, 'one');
        await Future<void>.delayed(pause);
        await ask(core, 'two');
        expect(pids(calls), hasLength(1));
      }

      // The limit counts from one check to the next, so a wrong stop comes within two limits.
      await Future.wait([
        session(beats: 25, pause: Duration.zero),
        session(beats: 0, pause: const Duration(milliseconds: 2 * limit + 200)),
      ]);
    });

    test('a continuation that fails before output retries once on a fresh process', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)], extra: {'dieOnContinue': true});
      final core = await start(h);

      await ask(core, 'one');
      await ask(core, 'two');

      final all = pids(calls);
      expect(all, hasLength(2));
      expect(lines(calls, all.last), hasLength(2));
    });

    for (final model in ['opus', 'claude-haiku-4-5']) {
      test('a resume, a new day, a reload, a fork and a compaction keep the start of each request: $model', () async {
        final h = Harness.create();
        final up = await FakeUpstream.start([
          for (var i = 0; i < longSessionRequests; i++) UpstreamReply(fixture: '$_fixtures/plain.jsonl'),
        ]);
        h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
        final calls = _fakeClaude(
          h,
          [
            'plain.jsonl',
            _plainAfterZeroTurns(h, 1),
            'plain.jsonl',
            for (final replayed in [3, 4, 4, 1]) _plainAfterZeroTurns(h, replayed),
          ],
          requests: 1,
          extra: {'ownBody': true},
        );

        await longSession(h, provider: 'claude-code', model: model);

        expectStable([for (final r in up.received) jsonDecode(utf8.decode(r.body)) as Map<String, Object?>]);
        // Only the reminder went to the warm process of the turn before it. All else needs a new one.
        expect(pids(calls), hasLength(longSessionRequests - 1));
      });
    }

    group('native tool and system prompt changes', () {
      const beta = 'mid-conversation-tool-changes-2026-07-01';

      /// A request body as Claude Code sends it: [shape] is one letter for each message, `u` or `a`.
      /// With [marked] it has a system prompt, an environment message and the cache marks of Claude Code.
      String chat(Harness h, String name, String shape, {bool marked = false}) {
        const mark = {
          'cache_control': {'type': 'ephemeral'},
        };
        const prompts = ['one', 'two', 'three'];
        var users = 0;
        final messages = <Map<String, Object?>>[
          for (final c in shape.split(''))
            c == 'u'
                ? {
                    'role': 'user',
                    'content': [
                      {'type': 'text', 'text': prompts[users++]},
                    ],
                  }
                : {
                    'role': 'assistant',
                    'content': [
                      {'type': 'text', 'text': 'Hi'},
                    ],
                  },
        ];
        if (marked) {
          messages.last['content'] = [
            {'type': 'text', 'text': prompts[users - 1], ...mark},
          ];
          messages.insert(1, {
            'role': 'system',
            'content': [
              {'type': 'text', 'text': 'environment', ...mark},
            ],
          });
        }
        final path = '${h.root.path}/$name.json';
        File(path).writeAsStringSync(
          jsonEncode({
            'model': 'claude-opus-5-5',
            'max_tokens': 64,
            if (marked)
              'system': [
                {'type': 'text', 'text': 'prompt', ...mark},
              ],
            'messages': messages,
          }),
        );
        return path;
      }

      /// Starts the fake upstream and claude for [shapes], one request body each.
      /// With [fresh], each call comes on a new process, which first replays the turns before it.
      Future<(Harness, FakeUpstream, File)> rig(List<String> shapes, {bool marked = false, bool fresh = false}) async {
        final h = Harness.create(context: false);
        final up = await FakeUpstream.start([for (final _ in shapes) UpstreamReply(fixture: '$_fixtures/plain.jsonl')]);
        h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
        final calls = _fakeClaude(
          h,
          [for (final (i, _) in shapes.indexed) fresh && i > 0 ? _plainAfterZeroTurns(h, i) : 'plain.jsonl'],
          requests: 1,
          bodies: [for (final (i, s) in shapes.indexed) chat(h, 'body$i', s, marked: marked)],
        );
        return (h, up, calls);
      }

      Map<String, Object?> sent(FakeUpstream up, int i) =>
          jsonDecode(utf8.decode(up.received[i].body)) as Map<String, Object?>;

      List<Map<String, Object?>> messagesOf(Map<String, Object?> body) => [
        for (final m in body['messages'] as List) (m as Map).cast<String, Object?>(),
      ];

      List<String> roles(Map<String, Object?> body) => [for (final m in messagesOf(body)) m['role'] as String];

      List<String> betas(FakeUpstream up, int i) => up.received[i].headers['anthropic-beta']!.split(',');

      /// The blocks of the system message at [index], as `type:name` (text blocks as `text`).
      List<String> blocks(Map<String, Object?> body, int index) => [
        for (final b in messagesOf(body)[index]['content'] as List)
          (b as Map)['type'] == 'text' ? 'text' : '${b['type']}:${(b['tool'] as Map)['name']}',
      ];

      test('a system prompt change becomes a system message before its assistant message; the worker stays', () async {
        final (h, up, calls) = await rig(['u', 'uau', 'uauau']);
        final ext = h.extension('ctx', '''
          local n = 0
          den.on("before_turn", function() n = n + 1; return "context " .. n end)
        ''');
        final core = await start(h, extensions: [ext], model: 'opus');

        for (final p in ['one', 'two', 'three']) {
          await ask(core, p);
        }

        expect(up.received, hasLength(3));
        expect(roles(sent(up, 0)), ['user']);
        expect(roles(sent(up, 1)), ['user', 'assistant', 'user', 'system']);
        expect(roles(sent(up, 2)), ['user', 'assistant', 'user', 'system', 'assistant', 'user', 'system']);
        final third = messagesOf(sent(up, 2));
        expect(jsonEncode(third[3]['content']), contains('context 2'));
        expect(jsonEncode(third[3]['content']), isNot(contains('context 3')));
        expect(jsonEncode(third[6]['content']), contains('context 3'));
        for (var i = 0; i < 3; i++) {
          expect(betas(up, i).where((b) => b == beta), hasLength(1), reason: 'call $i');
          expect(betas(up, i), containsAll(['claude-code-20250219', 'oauth-2025-04-20']));
        }
        final all = pids(calls);
        expect(all, hasLength(1));
        expect(lines(calls, all.single), hasLength(3));
        expect(lines(calls, all.single).every((u) => u['shouldQuery'] == null), isTrue);
      });

      test('an added tool is deferred with a tool_addition block; a removed tool gets a tool_removal block', () async {
        final (h, up, _) = await rig(['u', 'uau', 'uauau']);
        final ext = h.extension('late', '''
          local n = 0
          den.on("before_turn", function()
            n = n + 1
            if n == 2 then
              den.tool({ name = "extra", description = "late tool", parameters = { type = "object" },
                run = function() return "ok" end })
            end
          end)
        ''');
        final core = await start(h, extensions: [ext], model: 'opus');

        await ask(core, 'one');
        await ask(core, 'two');
        core.registry.tools.remove('write');
        await ask(core, 'three');

        final third = sent(up, 2);
        expect(roles(third), ['user', 'assistant', 'user', 'system', 'assistant', 'user', 'system']);
        expect(blocks(third, 3), ['tool_addition:mcp__den__extra']);
        expect(blocks(third, 6), ['tool_removal:mcp__den__write']);
        final tools = [for (final t in third['tools'] as List) (t as Map).cast<String, Object?>()];
        final names = [for (final t in tools) t['name']];
        final placeholder = names.indexOf('__den_deferred_placeholder__');
        expect(placeholder, greaterThan(0));
        expect(names.sublist(placeholder + 1), ['mcp__den__extra']);
        expect(names.sublist(0, placeholder), contains('mcp__den__write'));
        expect(tools[placeholder - 1]['cache_control'], {'type': 'ephemeral', 'ttl': '1h'});
        expect(tools.sublist(0, placeholder).any((t) => t.containsKey('defer_loading')), isFalse);
        expect(tools[placeholder]['defer_loading'], true);
        expect(tools.last['defer_loading'], true);
        // The second call saw the addition only.
        expect(roles(sent(up, 1)), ['user', 'assistant', 'user', 'system']);
        expect(blocks(sent(up, 1), 3), ['tool_addition:mcp__den__extra']);
      });

      /// Runs a core command or a client message and waits for its end.
      Future<void> run(Core core, Map<String, Object?> message) async {
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        core.send(message);
        await done;
      }

      test('a tool that an extension brings after a reload is a late one; the start of the request stays', () async {
        final (h, up, _) = await rig(['u', 'uau', 'uauau'], fresh: true);
        final late = h.extension('late', 'den.tool({ name = "late", run = function() return "" end })');
        File('${h.dataDir}/settings.json').writeAsStringSync(
          jsonEncode({
            'disabled': ['context', 'late'],
            'extensions': {
              'late': {'source': late, 'capabilities': <String>[]},
            },
          }),
        );
        final core = await start(h, model: 'opus');
        await ask(core, 'one');
        await run(core, {
          'type': 'extensions',
          'set': {'late': true},
        });
        await ask(core, 'two');
        await run(core, {
          'type': 'extensions',
          'set': {'late': false},
        });
        await ask(core, 'three');

        String prefix(int i) {
          final body = sent(up, i);
          final tools = (body['tools'] as List).takeWhile((t) => (t as Map)['name'] != '__den_deferred_placeholder__');
          // The mark is no part of what the API caches.
          return jsonEncode([
            body['system'],
            for (final t in tools) {...(t as Map)}..remove('cache_control'),
          ]);
        }

        expect(prefix(1), prefix(0));
        expect(prefix(2), prefix(0));
        expect(blocks(sent(up, 1), 3), ['tool_addition:mcp__den__late']);
        expect(blocks(sent(up, 2), 3), ['tool_addition:mcp__den__late']);
        expect(blocks(sent(up, 2), 6), ['tool_removal:mcp__den__late']);
      });

      test('a cancel in the middle of a reply ends the warm claude; the next prompt replays on a fresh one', () async {
        final (h, up, calls) = await rig(['u', 'uau', 'uauau'], fresh: true);
        up.replies[1] = UpstreamReply(fixture: '$_fixtures/plain.jsonl', stall: true);
        final core = await start(h, model: 'opus');
        await ask(core, 'one');
        final first = pids(calls).single;

        final errors = <Object?>[];
        final end = core.messages.firstWhere((m) {
          if (m['type'] == 'error') errors.add(m['message']);
          if (m['type'] == 'text_delta') core.send({'type': 'cancel'});
          return m['type'] == 'turn_end';
        });
        core.send({'type': 'prompt', 'text': 'two'});
        await end;
        expect(errors, ['cancelled']);
        expect(up.received, hasLength(2));
        await gone(first);

        await ask(core, 'three');
        expect(pids(calls), hasLength(2));
        expect(roles(sent(up, 2)), ['user', 'assistant', 'user', 'assistant', 'user']);
        expect(lines(calls, pids(calls).last, 'assistant'), hasLength(2));
      });

      test('a resumed session keeps the system messages that its first request had', () async {
        final (h, up, _) = await rig(['u', 'uau'], marked: true, fresh: true);
        final later = File('${h.root.path}/body1.json');
        later.writeAsStringSync(later.readAsStringSync().replaceFirst('environment', 'another day'));
        final first = await start(h, model: 'opus');
        await ask(first, 'one');
        closed.add(first);
        await first.close();

        final resumed = await Core.start(
          CoreOptions(dataDir: h.dataDir, cwd: h.workDir, resume: first.log.sessionId, env: h.env),
        );
        addTearDown(resumed.close);
        await ask(resumed, 'two');

        expect(roles(sent(up, 1)), ['user', 'system', 'assistant', 'user']);
        expect(blocks(sent(up, 1), 1), ['text']);
        expect(utf8.decode(up.received[1].body), contains('"environment"'));
        expect(utf8.decode(up.received[1].body), isNot(contains('another day')));
      });

      test('the marks of Claude Code and den stay within the 4 cache breakpoints of the API', () async {
        final (h, up, _) = await rig(['u', 'uau', 'uauau'], marked: true);
        final ext = h.extension('ctx', '''
          local n = 0
          den.on("before_turn", function() n = n + 1; return "context " .. n end)
        ''');
        final core = await start(h, extensions: [ext], model: 'opus');

        for (final p in ['one', 'two', 'three']) {
          await ask(core, p);
        }

        expect(up.received, hasLength(3));
        for (var i = 0; i < 3; i++) {
          final marks = '"cache_control"'.allMatches(utf8.decode(up.received[i].body)).length;
          expect(marks, lessThanOrEqualTo(4), reason: 'call $i');
        }
      });

      test('on a model without the beta there are no injected messages and no beta header', () async {
        final (h, up, _) = await rig(['u', 'uau']);
        final ext = h.extension('ctx', '''
          local n = 0
          den.on("before_turn", function()
            n = n + 1
            if n == 2 then
              den.tool({ name = "extra", description = "late tool", parameters = { type = "object" },
                run = function() return "ok" end })
            end
            return "context " .. n
          end)
        ''');
        _fakeClaude(
          h,
          ['plain.jsonl', _plainAfterZeroTurns(h, 1)],
          requests: 1,
          bodies: [chat(h, 'u0', 'u'), chat(h, 'u1', 'uau')],
        );
        final core = await start(h, extensions: [ext], model: 'claude-haiku-4-5');

        await ask(core, 'one');
        await ask(core, 'two');

        for (var i = 0; i < 2; i++) {
          expect(roles(sent(up, i)), isNot(contains('system')));
          expect(betas(up, i), isNot(contains(beta)));
          expect(jsonEncode(sent(up, i)), isNot(contains('defer_loading')));
        }
      });

      test('a lost assistant boundary fails the turn and sends nothing', () async {
        final (h, up, _) = await rig(['u', 'uau', 'uuu']);
        final ext = h.extension('ctx', '''
          local n = 0
          den.on("before_turn", function() n = n + 1; return "context " .. n end)
        ''');
        final core = await start(h, extensions: [ext], model: 'opus');
        await ask(core, 'one');
        await ask(core, 'two');

        final seen = <Map<String, Object?>>[];
        final done = core.messages.firstWhere((m) {
          seen.add(m);
          return m['type'] == 'turn_end';
        });
        core.send({'type': 'prompt', 'text': 'three'});
        await done;

        expect(
          seen.where((m) => m['type'] == 'error').map((m) => m['message']),
          contains(contains('lost an assistant boundary')),
        );
        expect(up.received, hasLength(2));
      });
    });
  });

  group('fidelity', () {
    String fx(String f) => '$_fixtures/$f';

    Future<(Harness, FakeUpstream, File)> setup(
      List<UpstreamReply> replies,
      List<String> fixtures, {
      List<String>? bodies,
    }) async {
      final h = Harness.create(context: false);
      final up = await FakeUpstream.start(replies);
      final calls = _fakeClaude(h, fixtures, requests: 1, bodies: bodies);
      h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
      return (h, up, calls);
    }

    const schemaTool = r"""
      den.tool({ name = "probe", description = "p", run = function() return "ok" end,
        parameters = { oneOf = { { required = { "a" } }, { required = { "b" } } },
          properties = { a = { type = { "string", "null" } },
            b = { anyOf = { { type = "string" }, { type = "null" } }, description = "kept" } } } })
      den.tool({ name = "bare", description = "b", run = function() return "ok" end, parameters = {} })
    """;

    test('tool schemas reach tools/list and the extra body normalised', () async {
      final (h, _, calls) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
      final ext = h.extension('probe', schemaTool);
      final (code, _, err) = await h.cli(['-e', ext, '--provider', 'claude-code', '--model', 'haiku', '-p', 'hi']);
      expect(code, 0, reason: err);
      final call = _calls(calls).single;
      final replies = [
        for (final l in call['stdin'] as List)
          if ((l as Map)['type'] == 'control_response' && ((l['response'] as Map)['response'] as Map).isNotEmpty)
            ((l['response'] as Map)['response'] as Map)['mcp_response'] as Map,
      ];
      final list = replies.map((r) => (r['result'] as Map)['tools']).whereType<List>().single;
      final probe = list.cast<Map>().singleWhere((t) => t['name'] == 'probe')['inputSchema'] as Map;
      expect(probe.keys, isNot(contains('oneOf')));
      expect(probe['type'], 'object');
      expect(probe['properties'], {
        'a': {'type': 'string'},
        'b': {'type': 'string', 'description': 'kept'},
      });
      final bare = list.cast<Map>().singleWhere((t) => t['name'] == 'bare')['inputSchema'] as Map;
      expect(bare, {'type': 'object', 'properties': <String, Object?>{}});

      // The settings file carries the extra body: native tools and the no-reasoning thinking branch.
      final settings = jsonDecode(call['settings'] as String) as Map;
      final body = jsonDecode((settings['env'] as Map)['CLAUDE_CODE_EXTRA_BODY'] as String) as Map;
      expect([
        for (final t in body['tools'] as List) (t as Map)['name'],
      ], containsAllInOrder(['mcp__den__bare', 'mcp__den__probe']));
      expect(body['thinking'], {'type': 'disabled'});
      expect(body['context_management'], {'edits': <Object?>[]});
    });

    test('a tool name that is too long or not ASCII fails before claude starts', () async {
      for (final name in ['x' * 51, 'caf\u00e9', 'a b']) {
        final (h, _, calls) = await setup([UpstreamReply(fixture: fx('plain.jsonl'))], ['plain.jsonl']);
        final ext = h.extension('bad', 'den.tool({ name = "$name", description = "p", run = function() end })');
        final (code, _, err) = await h.cli(['-e', ext, '--provider', 'claude-code', '-p', 'hi']);
        expect(code, 1, reason: name);
        expect(err, contains('unique ASCII identifiers of at most 50 characters'), reason: name);
        expect(calls.existsSync(), isFalse, reason: name);
      }
    });

    test('a tool input that is not JSON fails the turn', () async {
      final h0 = Harness.create(context: false);
      final odd = '${h0.root.path}/odd.jsonl';
      final whole = File('$_fixtures/tool_call.jsonl').readAsStringSync();
      final broken = whole.replaceFirst(r's.txt\"}"}', r's.txt\""}');
      expect(broken, isNot(whole));
      File(odd).writeAsStringSync(broken);
      final (h, _, _) = await setup([UpstreamReply(fixture: odd)], ['tool_call.jsonl']);
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('relay failure json: '));
      expect(h.entries.where((e) => e['type'] == 'tool_call'), isEmpty);
    });

    test('a final message that differs from the stream fails the turn', () async {
      // The text deltas arrive in a block that the final message holds as thinking.
      final h0 = Harness.create(context: false);
      final odd = '${h0.root.path}/odd.jsonl';
      File(odd).writeAsStringSync(
        File(
          '$_fixtures/plain.jsonl',
        ).readAsStringSync().replaceFirst('"content_block":{"type":"text"', '"content_block":{"type":"thinking"'),
      );
      final (h, _, _) = await setup([UpstreamReply(fixture: odd)], ['plain.jsonl']);
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      expect(code, 1);
      expect(err, contains('final response differs'));
    });

    group('signed thinking', () {
      late String signature;
      setUp(() {
        signature =
            [
                  for (final l in File('$_fixtures/thinking.jsonl').readAsLinesSync())
                    if (l.contains('signature_delta')) ((jsonDecode(l) as Map)['event'] as Map)['delta']['signature'],
                ].single
                as String;
      });

      /// Two prompts on one core; [edit] may change the log between them. Returns the 2nd upstream body.
      Future<String> twoTurns({void Function(Core core)? edit, String? second, String? command}) async {
        final h = Harness.create(context: false);
        final up = await FakeUpstream.start([
          UpstreamReply(fixture: fx('thinking.jsonl')),
          UpstreamReply(fixture: fx('plain.jsonl')),
        ]);
        // An edit changes den's history, so the second prompt replays on a fresh process.
        _fakeClaude(
          h,
          ['thinking.jsonl', _plainAfterZeroTurns(h, 1)],
          requests: 1,
          bodies: [
            'request.json',
            second ?? (edit == null ? 'relay_thinking.request.json' : 'relay_thinking_edited.request.json'),
          ],
        );
        h.vars['DEN_CLAUDE_UPSTREAM'] = up.url;
        Future<Core> open([String? resume]) async {
          final core = await Core.start(
            CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'claude-code', resume: resume, env: h.env),
          );
          addTearDown(core.close);
          return core;
        }

        var core = await open();
        for (final p in ['q1', 'q2']) {
          final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
          core.send({'type': 'prompt', 'text': p});
          await done;
          if (p == 'q1') edit?.call(core);
          if (p == 'q1' && command == 'restart') {
            await core.close();
            core = await open(core.log.sessionId);
          } else if (p == 'q1' && command != null) {
            final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
            core.send({'type': 'command', 'name': command});
            await done;
          }
        }
        expect(up.received, hasLength(2));
        return utf8.decode(up.received[1].body);
      }

      test('the signed thinking block is replayed byte for byte', () async {
        final body = await twoTurns();
        expect(
          body,
          contains(
            '{"role":"assistant","content":[{"type":"thinking","thinking":"","signature":"$signature"},'
            '{"type":"text","text":"391"}]}',
          ),
        );
      });

      for (final command in ['reload', 'fork', 'restart']) {
        test('the signed thinking stays after a $command', () async {
          final body = await twoTurns(command: command, second: 'relay_thinking_edited.request.json');
          expect(body, contains('"signature":"$signature"'));
        });
      }

      test('an edited assistant text replays without thinking', () async {
        final body = await twoTurns(
          edit: (core) {
            final reply = core.log.entries.lastWhere((e) => e['type'] == 'assistant');
            (reply['data'] as Map)['text'] = '392';
          },
        );
        expect(body, isNot(contains('thinking')));
        expect(body, contains('{"role":"assistant","content":[{"type":"text","text":"392"}]}'));
      });

      test('after a switch to another provider and back, the thinking from before the switch is dropped', () async {
        final body = await twoTurns(
          second: 'relay_thinking.request.json',
          edit: (core) {
            core.send({'type': 'model', 'provider': 'echo'});
            core.send({'type': 'model', 'provider': 'claude-code', 'model': null});
          },
        );
        expect(body, isNot(contains('thinking')));
        expect(body, contains('{"role":"assistant","content":[{"type":"text","text":"391"}]}'));
      });
    });
  });

  group('setup checks', () {
    const loggedOut = '{"loggedIn":false,"authMethod":"none"}';

    Future<String> command(Harness h, String name) async {
      final core = await h.core(provider: 'claude-code');
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end' || m['type'] == 'error');
      core.send({'type': 'command', 'name': name, 'args': ''});
      final end = await done;
      return (end['text'] ?? end['message']) as String;
    }

    Future<(int, String)> run(Harness h) async {
      final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);
      return (code, err);
    }

    File authLog(File calls) => File('${calls.path.replaceFirst('.calls.jsonl', '')}.auth');

    test('a logged-in `auth status` lets the turn run, with leading noise tolerated', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(
        h,
        ['plain.jsonl'],
        extra: {'auth': 'warming up...\n{"loggedIn":true,"subscriptionType":"max"}'},
      );
      final (code, err) = await run(h);
      expect(code, 0, reason: err);
      expect(authLog(calls).readAsLinesSync(), ['auth status']);
    });

    test('a logged-out account stops the turn before any process starts', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(h, ['plain.jsonl'], extra: {'auth': loggedOut, 'authExit': 1});
      final (code, err) = await run(h);
      expect(code, isNot(0));
      expect(err, contains('Claude Code is installed but not logged in. Run `claude auth login`'));
      expect(calls.existsSync(), isFalse);
    });

    test('garbage from `auth status` is reported as a failed check, not as a logout', () async {
      final h = Harness.create(context: false);
      _fakeClaude(h, ['plain.jsonl'], extra: {'auth': 'segfault, core dumped', 'authExit': 139});
      final (code, err) = await run(h);
      expect(code, isNot(0));
      expect(err, contains('Claude Code status check failed (exit 139): unexpected auth status output: segfault'));
      expect(err, isNot(contains('not logged in')));
    });

    test('a missing executable says Claude Code is not installed', () async {
      final h = Harness.create(context: false);
      h.vars['DEN_CLAUDE_BIN'] = '${h.root.path}/no-such-claude';
      final (code, err) = await run(h);
      expect(code, isNot(0));
      expect(err, contains('Claude Code is not installed'));
    });

    test('two turns within 60 s run `auth status` once', () async {
      final h = Harness.create(context: false);
      // The warm worker dies on the second turn; the retry spawns a second process.
      final calls = _fakeClaude(h, ['plain.jsonl', _plainAfterZeroTurns(h, 1)], extra: {'dieOnContinue': true});
      final core = await h.core(provider: 'claude-code');
      for (final p in ['one', 'two']) {
        final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
        core.send({'type': 'prompt', 'text': p});
        await done;
      }
      expect(_calls(calls), hasLength(2)); // two processes
      expect(authLog(calls).readAsLinesSync(), hasLength(1));
    });

    test('/claude-code-status reports the login and the plan', () async {
      final h = Harness.create(context: false);
      _fakeClaude(h, ['plain.jsonl']);
      expect(await command(h, 'claude-code-status'), 'Claude Code is installed and logged in (max)');
    });

    test('/claude-code-status reports a logout and a missing install', () async {
      final h = Harness.create(context: false);
      _fakeClaude(h, ['plain.jsonl'], extra: {'auth': loggedOut});
      expect(await command(h, 'claude-code-status'), contains('not logged in'));
      final g = Harness.create(context: false);
      g.vars['DEN_CLAUDE_BIN'] = '${g.root.path}/no-such-claude';
      expect(await command(g, 'claude-code-status'), contains('not installed'));
    });

    test('the provider lists the models of the initialize response by full id, without default', () async {
      final h = Harness.create(context: false);
      _fakeClaude(
        h,
        ['plain.jsonl'],
        extra: {
          'models': [
            {
              'value': 'default',
              'resolvedModel': 'claude-opus-5-6',
              'displayName': 'Default (recommended)',
              'description': 'Opus 5.6',
            },
            {'value': 'opus', 'resolvedModel': 'claude-opus-5-6', 'displayName': 'Opus 5.6', 'description': ''},
            {
              'value': 'claude-opus-5-6',
              'resolvedModel': 'claude-opus-5-6',
              'displayName': 'Opus 5.6 again',
              'description': '',
            },
            {
              'value': 'claude-haiku-4-5-20251001',
              'resolvedModel': 'claude-haiku-4-5-20251001',
              'displayName': 'Haiku 4.5',
              'description': 'Fastest',
            },
            {'value': 'claude-new-9[1m]', 'displayName': 'New 1M', 'description': ''},
            {'value': 'claude-new-9', 'displayName': 'New', 'description': ''},
            {'value': 7},
          ],
        },
      );
      final core = await h.core(provider: 'claude-code');
      final reply = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
      core.send({'type': 'models'});
      final models = (await reply)['models'] as List;
      expect(models.where((m) => (m as Map)['provider'] == 'claude-code'), [
        {'provider': 'claude-code', 'model': 'claude-opus-5-6', 'name': 'Opus 5.6', 'context_window': 1000000},
        {
          'provider': 'claude-code',
          'model': 'claude-haiku-4-5-20251001',
          'name': 'Haiku 4.5',
          'context_window': 200000,
        },
        {'provider': 'claude-code', 'model': 'claude-new-9[1m]', 'name': 'New 1M', 'context_window': 1000000},
        {'provider': 'claude-code', 'model': 'claude-new-9', 'name': 'New', 'context_window': 200000},
      ]);
    });

    test('DEN_CLAUDE_CONFIG_DIR becomes CLAUDE_CONFIG_DIR for the child', () async {
      final h = Harness.create(context: false);
      final calls = _fakeClaude(
        h,
        ['plain.jsonl'],
        extra: {
          'models': [
            {'value': 'default', 'displayName': 'D', 'description': ''},
          ],
        },
      );
      h.vars['DEN_CLAUDE_CONFIG_DIR'] = '${h.root.path}/cfg';
      // The child must not inherit them either.
      Directory(h.dataDir).createSync(recursive: true);
      File('${h.dataDir}/.env').writeAsStringSync('DISABLE_TELEMETRY=1\nCLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1\n');
      final core = await h.core(provider: 'claude-code');
      final reply = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
      core.send({'type': 'models'});
      await reply;
      final probe = jsonDecode(File('${calls.path.replaceFirst('.calls.jsonl', '')}.probe').readAsStringSync()) as Map;
      expect(probe['env'], '${h.root.path}/cfg');
      expect(probe['quiet'], isEmpty, reason: 'with these flags Claude Code lists fewer models, without numbers');
    });
  });
}
