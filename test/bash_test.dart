import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'command_list_test.dart' show act, command;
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

  group('background jobs', () {
    Map<String, Object?> call(String id, Map<String, Object?> input) => {
      'tool_calls': [
        {'id': id, 'name': 'bash', 'input': input},
      ],
    };

    /// Sends one prompt and waits for the end of [turns] turns.
    Future<void> run(Core core, {int turns = 1}) async {
      final done = core.messages.where((m) => m['type'] == 'turn_end').take(turns).drain<void>();
      core.send({'type': 'prompt', 'text': 'go'});
      await done;
    }

    List<Map> data(Harness h, String type) => [
      for (final e in h.entries)
        if (e['type'] == type) e['data'] as Map,
    ];

    test('the call returns at once; the end of the job starts a turn that reads the output', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 0.5; echo built; exit 3', 'background': true}),
          {'text': 'Waiting.'},
          call('b2', {'job': 1}),
          {'text': 'It failed.'},
        ]);

      await run(await h.core(interactive: true), turns: 2);

      final results = data(h, 'tool_result');
      expect(results.first['content'], '[job 1 started]');
      expect(results.last, {'id': 'b2', 'content': 'built\n[exit code 3]', 'is_error': true});
      final notice = data(h, 'user').last;
      expect(notice['label'], matches(RegExp(r'^Background job 1 ended after \d+ s: \[exit code 3\]$')));
      expect(notice['text'], startsWith('${notice['label']}\nCommand: '), reason: 'so the TUI shows it once');
      expect(notice['text'], isNot(contains('built\n')));
    });

    test('a job runs where someone drives a den that owns no terminal', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 0.5; echo built', 'background': true}),
          {'text': 'Waiting.'},
          {'text': 'It is built.'},
        ]);

      await run(await h.core(interactive: true, terminal: false), turns: 2);

      expect(data(h, 'tool_result').single['content'], '[job 1 started]');
      expect(data(h, 'user').last['label'], matches(RegExp(r'^Background job 1 ended after \d+ s: \[exit code 0\]$')));
    });

    test('the footer shows the running jobs, and /jobs lists all', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 60', 'background': true}),
          call('b2', {'command': 'sleep 61', 'background': true}),
          {'text': 'Started.'},
          call('b3', {'job': 1, 'stop': true}),
          call('b4', {'job': 2, 'stop': true}),
          {'text': 'Stopped.'},
        ]);
      final core = await h.core(interactive: true);
      final shown = <Object?>[];
      core.messages.where((m) => m['type'] == 'status' && m['id'] == 'bash').listen((m) => shown.add(m['text']));
      Future<List<Map<Object?, Object?>>> jobs() async =>
          (((await command(core, 'jobs'))['list'] as Map)['rows'] as List).cast();

      Map<Object?, Object?> widget() => (core.info['widgets'] as Map)['bash/jobs'] as Map;
      expect(widget()['rows'], isEmpty);
      expect(await jobs(), isEmpty);
      await run(core);
      expect([for (final row in widget()['rows'] as List) (row as Map)['label']], ['1: sleep 60', '2: sleep 61']);
      expect(widget(), allOf(containsPair('summary', '2 jobs'), containsPair('replaces', 'bash')));
      expect(shown, ['⚙ job 1: sleep 60', '⚙ 2 jobs · /jobs']);
      expect(await jobs(), [
        {'id': '1', 'mark': '⚙', 'label': '1: sleep 60', 'color': 'warning', 'since': isA<int>()},
        {'id': '2', 'mark': '⚙', 'label': '2: sleep 61', 'color': 'warning', 'since': isA<int>()},
      ]);

      await run(core);
      expect(shown.skip(2), ['⚙ job 2: sleep 61', null]);
      expect((await jobs()).last, {
        'id': '2',
        'mark': '■',
        'label': '2: sleep 61',
        'color': 'dim',
        'values': [
          {'text': 'stopped', 'color': 'dim'},
        ],
      });
    });

    test('in /jobs, enter shows the output and ctrl+x stops the job; one that ends changes the list', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': r"printf '# up\na ``` b\n'; sleep 60", 'background': true}),
          call('b2', {'command': 'while [ ! -e go ]; do sleep 0.05; done; exit 3', 'background': true}),
          {'text': 'Started.'},
          {'text': 'I see.'},
        ]);
      final core = await h.core(interactive: true);
      await run(core);
      expect((await command(core, 'jobs'))['list'], containsPair('title', 'background jobs'));

      var page = '';
      while (!page.contains('\n# up')) {
        page = '${(await act(core, 'jobs', 'enter', '1'))['text']}';
        // Without a timer in the loop, the output of a slow shell never gets in.
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        page,
        matches(r'^````\n\$ printf [^\n]*\n# up\na ``` b\n\[job 1 still runs, \d+ s\]\n````$'),
        reason: 'a code block, so that no line of the output is Markdown',
      );

      final stopped = await act(core, 'jobs', 'ctrl+x', '1');
      expect((stopped['text'], stopped['problem']), (null, null));
      expect(((stopped['list'] as Map)['rows'] as List).first, containsPair('mark', '■'));
      expect((await act(core, 'jobs', 'ctrl+x', '1'))['problem'], 'job 1 is over');

      final changed = core.messages.firstWhere((m) => m['type'] == 'list_changed');
      final told = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      h.file('go', '');
      expect((await changed)['command'], 'jobs');
      final list = core.messages.firstWhere((m) => m['type'] == 'list');
      core.send({'type': 'list', 'command': 'jobs'});
      final rows = ((await list)['list'] as Map)['rows'] as List;
      expect(rows.last, allOf(containsPair('mark', '✗'), containsPair('color', 'bad')));
      expect((rows.last as Map)['values'], [
        {'text': 'exit code 3', 'color': 'bad'},
      ]);
      await told;
    });

    test('a job that the user stops in /jobs is news for the model with the next prompt, once', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 60', 'background': true}),
          call('b2', {'command': 'sleep 61', 'background': true}),
          {'text': 'Started.'},
          {'text': 'I see.'},
          {'text': 'Yes.'},
        ]);
      final core = await h.core(interactive: true);
      await run(core);
      List<Object?> notes() => [
        for (final m in data(h, 'message'))
          if (m['extension'] == 'bash') m['text'],
      ];

      await command(core, 'jobs');
      for (final id in ['1', '2']) {
        expect((await act(core, 'jobs', 'ctrl+x', id))['problem'], isNull);
      }
      expect(data(h, 'user'), hasLength(1), reason: 'a stop starts no turn');
      expect(notes(), isEmpty);

      await run(core);
      await run(core);
      expect(notes(), [
        'The user stopped background job 1. Command: sleep 60\nThe user stopped background job 2. Command: sleep 61',
      ]);
    });

    test('after /new, a job of the session before is no news for the model', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 60', 'background': true}),
          call('b2', {'command': 'sleep 61', 'background': true}),
          {'text': 'Started.'},
          {'text': 'Hello.'},
        ]);
      final core = await h.core(interactive: true);
      await run(core);
      await command(core, 'jobs');
      expect((await act(core, 'jobs', 'ctrl+x', '1'))['problem'], isNull);
      await command(core, 'new');
      await command(core, 'jobs');
      expect((await act(core, 'jobs', 'ctrl+x', '2'))['problem'], isNull);

      final context = core.messages.firstWhere((m) => m['type'] == 'context');
      await run(core);
      core.send({'type': 'context'});
      expect('${await context}', isNot(contains('The user stopped')));
    });

    test('a cancel leaves the job running; stop ends it without a message', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'echo up; sleep 60', 'background': true}),
          call('b2', {'command': 'sleep 60'}),
          call('b3', {'job': 1}),
          call('b4', {'job': 1, 'stop': true}),
          {'text': 'Stopped.'},
        ]);
      final core = await h.core(interactive: true);
      final second = core.messages.firstWhere((m) => m['type'] == 'tool_call' && m['id'] == 'b2');
      final cancelled = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': 'go'});
      await second;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      core.send({'type': 'cancel'});
      await cancelled;

      await run(core);

      final results = {for (final r in data(h, 'tool_result')) r['id']: r};
      expect(results['b3']!['content'], matches(r'^up\n\[job 1 still runs, \d+ s\]$'));
      expect(results['b4'], {'id': 'b4', 'content': 'up\n[stopped]', 'is_error': false});
      expect(data(h, 'user'), hasLength(2));
    });

    test('den ends its jobs when it closes', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 1; echo late > late.txt', 'background': true}),
          {'text': 'Bye.'},
        ]);
      final core = await h.core(interactive: true);
      await run(core);

      await core.close();
      await Future<void>.delayed(const Duration(milliseconds: 1500));

      expect(File('${h.workDir}/late.txt').existsSync(), false);
      expect(data(h, 'error'), isEmpty);
    });

    test('/reload ends the jobs and starts no turn', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 60', 'background': true}),
          {'text': 'Started.'},
        ]);
      final core = await h.core(interactive: true);
      await run(core);

      final reloaded = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'reload'});
      await reloaded;
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(data(h, 'user'), hasLength(1));
      expect(data(h, 'error'), isEmpty);
    });

    test('a job that ends while /new waits does not write to the new session', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': 'sleep 0.3', 'background': true}),
          call('b2', {'command': 'sleep 1'}),
          {'text': 'Done.'},
        ]);
      final core = await h.core(interactive: true);
      final second = core.messages.firstWhere((m) => m['type'] == 'tool_call' && m['id'] == 'b2');
      final fresh = core.messages.firstWhere((m) => m['type'] == 'session');
      core.send({'type': 'prompt', 'text': 'go'});
      await second;
      core.send({'type': 'command', 'name': 'new'});
      await fresh;
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(core.log.entries.where((e) => e['type'] == 'user'), isEmpty);
    });

    test('the output of a running job stops at the last complete line, so half a secret never shows', () async {
      final h = Harness.create()
        ..script([
          call('b1', {'command': r'echo ready; printf half-a-sec; sleep 60', 'background': true}),
          call('b2', {'command': 'sleep 0.5'}),
          call('b3', {'job': 1}),
          {'text': 'Done.'},
        ]);

      await run(await h.core(interactive: true));

      expect(
        data(h, 'tool_result').last['content'],
        matches(r'^ready\n\[the last line is not complete yet\]\n\[job 1 still runs, \d+ s\]$'),
      );
    });

    test('a headless run refuses them, because den exits at the end of the turn', () async {
      final result = await runBash(Harness.create(), {'command': 'sleep 1', 'background': true});

      expect(result['is_error'], true);
      expect(result['content'], contains('no background jobs in a headless run'));
    });
  });
}
