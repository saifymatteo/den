// A fake `claude` for tests. It replays recorded stdout from
// test/fixtures/claude-code/ and checks the stdin protocol of ADR 0002.
//
// Config `<exe>.json`: {"fixtures": [path, ...], "overage": bool, "body": path,
// "requests": n, "bodies": [path, ...]}; call N plays fixture N and sends
// body N of `bodies` (default: `body`). Each call appends {args, env, stdin,
// relay, settings} to `<exe>.calls.jsonl`; `settings` is the text of the `--settings` file.
//
// Like the real CLI, before its model reply it POSTs the recorded request body
// (`body`, `requests` times, default 0) to `$ANTHROPIC_BASE_URL/v1/messages`
// with fake auth headers, and notes each {status, body} in `relay`. It does so
// only when the fixture has a model reply and ANTHROPIC_BASE_URL is set.
//
// It waits for the client where the real CLI would: for `initialize` before it
// answers it, for the answer to each `control_request`, for a `shouldQuery:
// false` user line before each zero-turn result, for the last user line before
// the model reply, and for the end of stdin before it exits.
//
// Config `ownBody`: it makes the request body from the system prompt and the stdin lines that it got, as the real CLI
// does, in place of a recorded one. The fields of `CLAUDE_CODE_EXTRA_BODY` in the settings go over it, such as the tools.
//
// Config `overage` bills the reply as overage; `resetsAt` (epoch seconds, null for none) is then the reset time.
//
// Config `dieWith`: at the last user line the process prints this text to stdout and to stderr, and exits with
// code 3 without a reply.
//
// Config `hang`: at real user line N (from 1) the process stops for good: no reply and no exit. Config
// `beats`: it first writes this many lines, one every 100 ms, before each reply.
//
// Config `dieOnContinue`: a further real user line makes the process exit with code 3, with no output.
//
// `claude auth status`: prints config `auth` (default a logged-in JSON) and exits with `authExit` (default 0);
// each run appends a line to `<exe>.auth`.
// Model probe (no `--system-prompt-file` in the args): answers the `initialize` control request with config
// `models` as a success `control_response`, then exits when stdin ends.
//
// Warm process: after its model reply the process keeps reading stdin. Each
// further real user line (no `shouldQuery`) plays the model reply of the next
// fixture (from its first `stream_event` or `assistant` line). Fixture N is the
// Nth play over all processes (counted in `<exe>.plays`). After each play the
// process writes `<exe>.spawn.<pid>.json` ({args, stdin, plays}), so a test sees
// it although den kills it; `<exe>.pids` lists the pids at start.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final exe = Platform.resolvedExecutable;
  final config = jsonDecode(File('$exe.json').readAsStringSync()) as Map;
  if (args.isNotEmpty && args.first == 'auth') {
    File('$exe.auth').writeAsStringSync('${args.join(' ')}\n', mode: FileMode.append);
    stdout.write(config['auth'] ?? '{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}');
    await stdout.flush();
    exit((config['authExit'] as int?) ?? 0);
  }
  if (!args.contains('--system-prompt-file')) {
    const quiet = ['DISABLE_TELEMETRY', 'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC'];
    File('$exe.probe').writeAsStringSync(
      jsonEncode({
        'args': args,
        'env': Platform.environment['CLAUDE_CONFIG_DIR'],
        'quiet': quiet.where(Platform.environment.containsKey).toList(),
      }),
    );
    await for (final raw in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      final line = jsonDecode(raw) as Map;
      if (line['type'] == 'control_request') {
        stdout.writeln(
          jsonEncode({
            'type': 'control_response',
            'response': {
              'subtype': 'success',
              'request_id': line['request_id'],
              'response': {'models': config['models']},
            },
          }),
        );
      }
    }
    exit(0);
  }
  final calls = File('$exe.calls.jsonl');
  final playsFile = File('$exe.plays');
  var n = playsFile.existsSync() ? int.parse(playsFile.readAsStringSync()) : 0;
  final fixtures = config['fixtures'] as List;
  final fixture = File(fixtures[n] as String).readAsLinesSync();
  File('$exe.pids').writeAsStringSync('$pid\n', mode: FileMode.append);
  var playsHere = 0;
  calls.writeAsStringSync('{}\n', mode: FileMode.append);
  final slot = calls.readAsLinesSync().length - 1;

  final input = StreamIterator(stdin.transform(utf8.decoder).transform(const LineSplitter()));
  final settings = File(args[args.indexOf('--settings') + 1]).readAsStringSync();
  final received = <Map>[];
  var zeroTurns = 0;
  final relayed = <Map>[];

  void record() {
    final env = {
      for (final e in Platform.environment.entries)
        if (RegExp(r'^(ANTHROPIC_|CLAUDE_CODE_|DISABLE_|ENABLE_TOOL_SEARCH)').hasMatch(e.key)) e.key: e.value,
    };
    // One line for each process, rewritten after each play: den may kill a warm process.
    final all = calls.readAsLinesSync();
    all[slot] = jsonEncode({'args': args, 'env': env, 'stdin': received, 'relay': relayed, 'settings': settings});
    calls.writeAsStringSync('${all.join('\n')}\n');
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

  /// The request for the lines so far. The relay puts the native content of den over the text of the replies.
  Map<String, Object?> ownBody() {
    final extraBody = ((jsonDecode(settings) as Map)['env'] as Map)['CLAUDE_CODE_EXTRA_BODY'] as String;
    final messages = <Object?>[];
    for (final line in received.where((l) => l['type'] == 'user' || l['type'] == 'assistant')) {
      final message = line['message'] as Map;
      // A warm process has its own replies in no stdin line.
      if (message['role'] == 'user' && messages.isNotEmpty && (messages.last as Map)['role'] == 'user') {
        messages.add({
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'reply'},
          ],
        });
      }
      messages.add({'role': message['role'], 'content': message['content']});
    }
    return {
      'model': 'claude-opus-5-5',
      'max_tokens': 64,
      'system': [
        {'type': 'text', 'text': File(args[args.indexOf('--system-prompt-file') + 1]).readAsStringSync()},
      ],
      'messages': messages,
      ...jsonDecode(extraBody) as Map<String, Object?>,
    };
  }

  Future<void> relay() async {
    final base = Platform.environment['ANTHROPIC_BASE_URL'];
    final body = config['body'];
    if (base == null || body is! String) return;
    final bodies = config['bodies'];
    final bytes = config['ownBody'] == true
        ? utf8.encode(jsonEncode(ownBody()))
        : File(bodies is List ? bodies[n] as String : body).readAsBytesSync();
    final client = HttpClient();
    for (var i = 0; i < ((config['requests'] as int?) ?? 0); i++) {
      try {
        final request = await client.postUrl(Uri.parse('$base/v1/messages'));
        request.headers
          ..set('content-type', 'application/json')
          ..set('authorization', 'Bearer sk-ant-fake-secret-value')
          ..set('x-api-key', 'fake-api-key-value')
          ..set('anthropic-version', '2023-06-01')
          ..set('anthropic-beta', 'claude-code-20250219,oauth-2025-04-20')
          ..set('accept-encoding', 'gzip');
        request.add(bytes);
        final response = await request.close();
        relayed.add({'status': response.statusCode, 'body': await utf8.decodeStream(response)});
      } on Object catch (e) {
        relayed.add({'status': null, 'error': e.runtimeType.toString()});
      }
    }
    client.close(force: true);
  }

  bool isUser(Map l) => l['type'] == 'user';
  bool isControl(Map l, String type) => l['type'] == type;

  bool isInit(Map l) => isControl(l, 'control_request') && (l['request'] as Map)['subtype'] == 'initialize';
  final mcp = fixture.any((l) => l.contains('"control_request"'));
  if (mcp) await waitFor('initialize', () => received.any(isInit));

  var exitCode = 0;
  Future<void> play(List<String> lines) async {
    var relayedThisPlay = false;
    for (final (i, raw) in lines.indexed) {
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
          await waitFor(
            'the last user line',
            () => received.where((l) => isUser(l) && l['shouldQuery'] == null).length > playsHere,
          );
          if (config['hang'] == playsHere + 1) await Completer<void>().future;
          for (var beat = 0; !relayedThisPlay && beat < (config['beats'] as int? ?? 0); beat++) {
            stdout.writeln('{"type":"system","subtype":"status"}');
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          if (config['dieWith'] case final String text) {
            stdout.writeln(text);
            stderr.writeln(text);
            await stdout.flush();
            await stderr.flush();
            exit(3);
          }
          if (!relayedThisPlay) {
            relayedThisPlay = true;
            await relay();
          }
        case 'rate_limit_event' when config['overage'] == true:
          final info = line['rate_limit_info'] as Map;
          info['isUsingOverage'] = true;
          if (config.containsKey('resetsAt')) info['resetsAt'] = config['resetsAt'];
        case 'result':
          exitCode = line['is_error'] == true ? 1 : 0;
      }
      // The last line ends den's turn, and then a test reads the files: write them first, or it can
      // read a file that is half written.
      if (i == lines.length - 1) {
        playsHere++;
        n++;
        playsFile.writeAsStringSync('$n');
        record();
        File(
          '$exe.spawn.$pid.json',
        ).writeAsStringSync(jsonEncode({'args': args, 'stdin': received, 'plays': playsHere}));
      }
      stdout.writeln(jsonEncode(line));
    }
  }

  await play(fixture);
  // The real CLI also exits only when stdin ends. A further real user line plays the next fixture.
  while (await input.moveNext()) {
    final line = jsonDecode(input.current) as Map;
    received.add(line);
    // Record before the reply: den can end its turn, and a test read this file, before play returns.
    File('$exe.spawn.$pid.json').writeAsStringSync(jsonEncode({'args': args, 'stdin': received, 'plays': playsHere}));
    if (config['dieOnContinue'] == true && isUser(line) && line['shouldQuery'] == null) {
      File('$exe.spawn.$pid.json').writeAsStringSync(jsonEncode({'args': args, 'stdin': received, 'plays': playsHere}));
      stderr.writeln('fake claude: stale worker');
      exit(3);
    }
    if (isUser(line) &&
        line['shouldQuery'] == null &&
        received.where((l) => isUser(l) && l['shouldQuery'] == null).length > playsHere &&
        n < fixtures.length) {
      final next = File(fixtures[n] as String).readAsLinesSync();
      final from = next.indexWhere((l) => l.contains('"type":"stream_event"') || l.contains('"type":"assistant"'));
      await play(next.sublist(from));
    }
  }
  record();
  await stdout.flush();
  exit(exitCode);
}
