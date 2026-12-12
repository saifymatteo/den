import 'dart:async';

import 'package:test/test.dart';

import 'support/harness.dart';

/// Runs one bash tool call through the headless CLI and returns its tool_result data.
Future<Map> runBash(Harness h, Map<String, Object?> input) async {
  h.script([
    {
      'tool_calls': [
        {'id': 'b1', 'name': 'bash', 'input': input},
      ],
    },
    {'text': 'Done.'},
  ]);
  final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'run it']);
  expect(err, isEmpty);
  expect(code, 0);
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

void main() {
  test('bash returns stdout, stderr and the exit code', () async {
    final h = Harness.create();

    final result = await runBash(h, {'command': 'echo out; echo err >&2; exit 3'});

    expect(result['is_error'], true);
    expect(result['content'], contains('out\n'));
    expect(result['content'], contains('err\n'));
    expect(result['content'], endsWith('[exit code 3]'));
  });

  test('a command past its timeout is killed and the result says so', () async {
    final h = Harness.create();
    final watch = Stopwatch()..start();

    final result = await runBash(h, {'command': 'echo started; sleep 30; echo never', 'timeout': 1});

    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    expect(result['is_error'], true);
    expect(result['content'], startsWith('started\n'));
    expect(result['content'], isNot(contains('never')));
    expect(result['content'], endsWith('[timed out after 1 s; the command was killed]'));
  });

  test('output above the limit keeps the end and says how much was cut', () async {
    final h = Harness.create();

    // 200 000 bytes: 20 000 lines of 9 digits and a newline.
    final result = await runBash(h, {
      'command': r'i=0; while [ $i -lt 20000 ]; do printf "%09d\n" $i; i=$((i+1)); done',
    });

    final content = result['content'] as String;
    expect(result['is_error'], false);
    expect(content, startsWith('[148800 bytes of output cut; the end is kept]\n'));
    expect(content, contains('000019999\n[exit code 0]'));
    expect(content, isNot(contains('000000000')));
  });

  test('output streams to clients, and a cancel kills the command and logs what was received', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': 'b1',
              'name': 'bash',
              'input': {'command': 'echo started; sleep 30 & wait; echo never'},
            },
          ],
        },
        {'text': 'Not reached.'},
      ]);
    final core = await h.core();
    final seen = <Map<String, Object?>>[];
    final done = Completer<void>();
    core.messages.listen((m) {
      seen.add(m);
      if (m['type'] == 'tool_output') core.send({'type': 'cancel'});
      if (m['type'] == 'turn_end') done.complete();
    });
    final watch = Stopwatch()..start();

    core.send({'type': 'prompt', 'text': 'run it'});
    await done.future;

    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    expect(seen.firstWhere((m) => m['type'] == 'tool_output'), {
      'type': 'tool_output',
      'id': 'b1',
      'text': 'started\n',
    });
    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result, {'id': 'b1', 'content': 'started\n[killed: cancelled]', 'is_error': true});
    expect(h.entries.where((e) => e['type'] == 'assistant'), hasLength(1), reason: 'no model call after a cancel');
    expect(seen.last, {'type': 'turn_end', 'text': ''});
  });
}
