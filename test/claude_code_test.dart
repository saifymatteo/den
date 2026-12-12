import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

const _fixtures = 'test/fixtures/claude-code';

/// The fake `claude` (test/support/fake_claude.dart), compiled once.
late String _fakeExe;

/// A copy of the fake `claude` in [h] that replays [fixtures], one per call.
/// Returns the file where the fake records each call.
File _fakeClaude(Harness h, List<String> fixtures, {bool overage = false}) {
  final exe = '${h.root.path}/claude${Platform.isWindows ? '.exe' : ''}';
  File(_fakeExe).copySync(exe);
  File('$exe.json').writeAsStringSync(
    jsonEncode({
      'fixtures': [for (final f in fixtures) File('$_fixtures/$f').absolute.path],
      'overage': overage,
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
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  test('a plain reply streams through den with the model flag and the window of the model', () async {
    final h = Harness.create();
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
    expect(err, 'meter: 965 / 1000000 tokens\n');
    final call = _calls(calls).single;
    final args = call['args'] as List;
    expect(args.sublist(0, 3), ['-p', '--model', 'haiku']);
    expect(args, containsAllInOrder(['--max-turns', '1', '--permission-mode', 'dontAsk']));
    expect(call['env'], containsPair('CLAUDE_CODE_DISABLE_AUTO_MEMORY', '1'));
    expect((call['env'] as Map).containsKey('ANTHROPIC_API_KEY'), isFalse);
    final history = (call['stdin'] as List).where(
      (l) => (l as Map)['type'] != 'control_request' && l['type'] != 'control_response',
    );
    expect(history, _stdinFixture('plain.stdin.jsonl'));
    final usage = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(usage['usage'], {'input': 2, 'output': 7, 'cache_read': 956, 'cache_write': 0});
  });

  test('a tool round trip: den runs the refused tool call and replays the history with zero turns', () async {
    final h = Harness.create()..file('notes.txt', 'The secret word is PAPAYA.');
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
    // The previous user line carries the prompt cache marker (#26); the rest matches the recording.
    final marked = ((history.first as Map)['message']['content'] as List).last as Map;
    expect(marked.remove('cache_control'), {'type': 'ephemeral', 'ttl': '1h'});
    expect(history, _stdinFixture('tool_result.stdin.jsonl'));
  });

  test('a logged-out claude stops with the login hint', () async {
    final h = Harness.create();
    _fakeClaude(h, ['logged_out.jsonl']);

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('Run `claude auth login`'));
  });

  test('overage billing in a rate limit event is an error', () async {
    final h = Harness.create();
    _fakeClaude(h, ['plain.jsonl'], overage: true);

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'Say hi in two words.']);

    expect(code, 1);
    expect(err, contains('overage'));
  });

  test('a missing claude executable says to install Claude Code', () async {
    final h = Harness.create();
    h.vars['DEN_CLAUDE_BIN'] = '${h.root.path}/no-claude';

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('Install Claude Code'));
  });

  test('a billing switch in the environment stops the provider before it starts claude', () async {
    final h = Harness.create();
    final calls = _fakeClaude(h, ['plain.jsonl']);
    h.vars['ANTHROPIC_BASE_URL'] = 'http://localhost:1';

    final (code, _, err) = await h.cli(['--provider', 'claude-code', '-p', 'hi']);

    expect(code, 1);
    expect(err, contains('ANTHROPIC_BASE_URL is set'));
    expect(calls.existsSync(), isFalse);
  });
}
