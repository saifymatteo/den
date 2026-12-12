// A fake `claude` for tests. It replays recorded stdout from
// test/fixtures/claude-code/ and checks the stdin protocol of ADR 0002.
//
// Config `<exe>.json`: {"fixtures": [path, ...], "overage": bool}; call N plays
// fixture N. Each call appends {args, env, stdin} to `<exe>.calls.jsonl`.
//
// It waits for the client where the real CLI would: for `initialize` before it
// answers it, for the answer to each `control_request`, for a `shouldQuery:
// false` user line before each zero-turn result, for the last user line before
// the model reply, and for the end of stdin before it exits.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final exe = Platform.resolvedExecutable;
  final config = jsonDecode(File('$exe.json').readAsStringSync()) as Map;
  final calls = File('$exe.calls.jsonl');
  final n = calls.existsSync() ? calls.readAsLinesSync().length : 0;
  final fixture = File((config['fixtures'] as List)[n] as String).readAsLinesSync();

  final input = StreamIterator(stdin.transform(utf8.decoder).transform(const LineSplitter()));
  final received = <Map>[];
  var zeroTurns = 0;

  void record() {
    final env = {
      for (final e in Platform.environment.entries)
        if (RegExp(r'^(ANTHROPIC_|CLAUDE_CODE_|DISABLE_|ENABLE_TOOL_SEARCH)').hasMatch(e.key)) e.key: e.value,
    };
    calls.writeAsStringSync('${jsonEncode({'args': args, 'env': env, 'stdin': received})}\n', mode: FileMode.append);
  }

  /// Reads stdin until [ready] holds. Exits with code 2 when stdin ends first.
  Future<void> waitFor(String what, bool Function() ready) async {
    while (!ready()) {
      if (!await input.moveNext()) {
        record();
        stderr.writeln('fake claude: stdin closed while waiting for $what');
        exit(2);
      }
      received.add(jsonDecode(input.current) as Map);
    }
  }

  bool isUser(Map l) => l['type'] == 'user';
  bool isControl(Map l, String type) => l['type'] == type;

  bool isInit(Map l) => isControl(l, 'control_request') && (l['request'] as Map)['subtype'] == 'initialize';
  final mcp = fixture.any((l) => l.contains('"control_request"'));
  if (mcp) await waitFor('initialize', () => received.any(isInit));

  var exitCode = 0;
  for (final raw in fixture) {
    final line = jsonDecode(raw) as Map<String, Object?>;
    switch (line['type']) {
      case 'control_response':
        (line['response'] as Map)['request_id'] = received.firstWhere(isInit)['request_id'];
      case 'control_request':
        stdout.writeln(raw);
        final id = line['request_id'];
        await waitFor(
          'the answer to $id',
          () => received.any((l) => isControl(l, 'control_response') && (l['response'] as Map)['request_id'] == id),
        );
        continue;
      case 'result' when line['num_turns'] == 0:
        zeroTurns++;
        await waitFor(
          'a shouldQuery:false user line',
          () => received.where((l) => isUser(l) && l['shouldQuery'] == false).length >= zeroTurns,
        );
      case 'stream_event' || 'assistant':
        await waitFor('the last user line', () => received.any((l) => isUser(l) && l['shouldQuery'] == null));
      case 'rate_limit_event' when config['overage'] == true:
        (line['rate_limit_info'] as Map)['isUsingOverage'] = true;
      case 'result':
        exitCode = line['is_error'] == true ? 1 : 0;
    }
    stdout.writeln(jsonEncode(line));
  }
  // The real CLI also exits only when stdin ends.
  while (await input.moveNext()) {
    received.add(jsonDecode(input.current) as Map);
  }
  record();
  await stdout.flush();
  exit(exitCode);
}
