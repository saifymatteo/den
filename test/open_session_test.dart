import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'resume_command_test.dart' show prompt, sessions;
import 'support/harness.dart';

/// A provider `talk` with the models `small` and `large`. Its reply names the model and the level, then has the texts
/// of the last user message.
String _talk(Harness h) => h.extension('talk', '''
  den.provider({ name = "talk", context_window = 1000,
    models = function() return { { id = "small" }, { id = "large", context_window = 5000 } } end,
    stream = function(request, emit)
      local texts = {}
      for _, block in ipairs(request.messages[#request.messages].content) do texts[#texts + 1] = block.text end
      emit({ type = "text", text = (request.model or "default") .. " " .. request.level .. ": " .. table.concat(texts, " + ") })
    end })
''');

/// An extension whose command `/go` runs the Lua [body], with the argument `text` and the id `session` of the session.
String _opener(Harness h, String body, {String more = ''}) => h.extension(
  'opener',
  '''
  local session
  den.on("session_start", function(event) session = event.session_id end)
  $more
  den.command("go", function(text) $body end, { argument = { name = "text", description = "What to do" } })
''',
  capabilities: ['session.open', 'prompt'],
);

/// Runs a command, waits for its turn if it started one, and returns all that the core sent.
Future<List<Map<String, Object?>>> _run(Core core, String name, [String args = '']) async {
  final seen = <Map<String, Object?>>[];
  final listening = core.messages.listen(seen.add);
  final turn = core.messages.firstWhere((m) => m['type'] == 'turn_end')..ignore();
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': args});
  if ((await end)['prompted'] == true) await turn;
  await pumpEventQueue();
  await listening.cancel();
  return seen;
}

List<Object?> _errors(List<Map<String, Object?>> seen) => [
  for (final m in seen)
    if (m['type'] == 'error') m['message'],
];

Object? _reply(List<Map<String, Object?>> seen) => seen.lastWhere((m) => m['type'] == 'turn_end')['text'];

int _logs(Harness h) =>
    Directory('${h.dataDir}/sessions').listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl')).length;

void main() {
  test('opens a session with a model and a level, and sends the prompt there', () async {
    final h = Harness.create(context: false);
    final opener = _opener(h, 'den.session.open({ model = "talk/large", level = "high", prompt = text })');
    final core = await h.core(extensions: [_talk(h), opener]);
    final old = core.log.file;

    final seen = await _run(core, 'go', 'fix the footer');

    expect(_errors(seen), isEmpty);
    expect(_reply(seen), 'large high: fix the footer');
    final session = seen.singleWhere((m) => m['type'] == 'session');
    expect(session['log'], isNot(old.path));
    expect(session, allOf(containsPair('provider', 'talk'), containsPair('model', 'large')));
    expect(session, allOf(containsPair('level', 'high'), containsPair('meter', containsPair('limit', 5000))));
    expect(old.readAsStringSync(), isNot(contains('fix the footer')));
    expect(old.readAsStringSync(), isNot(contains('large')), reason: 'the old session keeps its model');
  });

  test('without a model and a level, the session keeps those of now', () async {
    final h = Harness.create(context: false);
    final core = await h.core(
      extensions: [_talk(h), _opener(h, 'den.session.open({ prompt = text })')],
      provider: 'talk',
      model: 'small',
    );
    core.send({'type': 'level', 'level': 'low'});

    expect(_reply(await _run(core, 'go', 'hi')), 'small low: hi');
  });

  test('returns the id of the new session, where the command goes on', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_opener(h, 'return den.session.open({}) .. " " .. session')]);

    final text = (await _run(core, 'go')).last['text'];

    expect(text, '${core.log.sessionId} ${core.log.sessionId}');
    expect(_logs(h), 2);
  });

  test('/resume has the session under its parent', () async {
    final h = Harness.create(context: false);
    final core = await h.core(
      extensions: [_talk(h), _opener(h, 'den.session.open({ parent = session, prompt = text })')],
      provider: 'talk',
    );
    await prompt(core, 'plan it');
    final parent = core.log.sessionId;
    await _run(core, 'go', 'build it');

    final list = {for (final s in await sessions(core)) s['label']: s};

    expect(list['build it'], allOf(containsPair('id', core.log.sessionId), containsPair('parent', parent)));
    expect(list['plan it'], isNot(contains('parent')));
  });

  group('the old session stays open and nothing is sent', () {
    for (final (what, spec, problem) in [
      ('an unknown model', 'model = "talk/huge"', 'unknown model "talk/huge"'),
      ('an unknown provider', 'model = "nobody/large"', 'no provider "nobody"'),
      ('a model without a provider', 'model = "large"', '"<provider>/<model>"'),
      ('a provider whose list fails', 'model = "broken/x"', 'cannot list the models of broken'),
      ('an unknown level', 'level = "max"', 'unknown thinking level "max"'),
      ('an unknown parent', 'parent = "nope"', 'no session "nope"'),
      ('a record that is a text', 'record = "x"', 'record must be a table with names'),
      ('a field with a typo', 'modle = "talk/large"', 'unknown field "modle"'),
      ('an unknown command', 'prompt = "/skill:nope do it"', 'unknown command /skill:nope'),
      ('a command of den', 'prompt = "/new"', '/new cannot be the first prompt'),
      ('a command that refuses its argument', 'prompt = "/plain x"', '/plain does not accept "x"'),
    ]) {
      test('after $what', () async {
        final h = Harness.create(context: false);
        final more = '''
          den.command("plain", function() end)
          den.provider({ name = "broken", stream = function() end, models = function() error("offline", 0) end })
        ''';
        final body = 'den.session.open({ prompt = "hi", message = "more", $spec })';
        final core = await h.core(
          extensions: [
            _talk(h),
            _opener(
              h,
              body.replaceFirst('prompt = "hi", ', spec.startsWith('prompt') ? '' : 'prompt = "hi", '),
              more: more,
            ),
          ],
          provider: 'talk',
          model: 'small',
        );
        final old = core.log.sessionId;

        final seen = await _run(core, 'go');

        expect(_errors(seen).single, allOf(contains('den.session.open: '), contains(problem)));
        expect(seen.map((m) => m['type']), isNot(anyOf(contains('session'), contains('prompt'))));
        expect(seen.last, containsPair('failed', true));
        expect((core.log.sessionId, _logs(h)), (old, 1));
        expect(core.info['model'], 'small');
        await prompt(core, 'still here');
        expect(core.log.sessionId, old);
      });
    }

    test('without a provider', () async {
      final h = Harness.create();
      final core = await h.core(
        extensions: [_opener(h, 'den.session.open({ prompt = "hi" })')],
        provider: null,
        interactive: true,
      );
      final old = core.log.sessionId;

      expect(_errors(await _run(core, 'go')).single, contains('no model is selected'));
      expect(core.log.sessionId, old);
    });
  });

  test('a command can try again after an error', () async {
    final h = Harness.create(context: false);
    final body = '''
      local ok = pcall(den.session.open, { model = "talk/huge", prompt = text })
      if not ok then den.session.open({ model = "talk/small", prompt = text }) end
    ''';
    final core = await h.core(extensions: [_talk(h), _opener(h, body)]);

    expect(_reply(await _run(core, 'go', 'hi')), 'small medium: hi');
    expect(_logs(h), 2);
  });

  test('session_start of the new session gets the record', () async {
    final h = Harness.create();
    final core = await h.core(
      extensions: [
        _opener(
          h,
          'den.session.open({ record = { task = text } })',
          more: '''
            den.on("session_start", function(event)
              den.ui.status("start", den.json.encode({ event.resumed, #event.history, event.records }))
            end)
          ''',
        ),
      ],
    );

    final seen = await _run(core, 'go', 'the footer');

    final status = seen.lastWhere((m) => m['type'] == 'status')['text'] as String;
    expect(jsonDecode(status), [
      false,
      0,
      [
        {'task': 'the footer'},
      ],
    ]);
  });

  group('is refused', () {
    test('during a turn', () async {
      final h = Harness.create(context: false)
        ..script([
          {
            'tool_calls': [
              {'id': '1', 'name': 'jump', 'input': <String, Object?>{}},
            ],
          },
          {'text': 'Done.'},
        ]);
      final tool = 'den.tool({ name = "jump", run = function() den.session.open({ prompt = "hi" }) end })';
      final core = await h.core(extensions: [_opener(h, '', more: tool)]);
      final old = core.log.sessionId;
      final result = core.messages.firstWhere((m) => m['type'] == 'tool_result');

      await prompt(core, 'jump');

      expect((await result)['content'], contains('den.session.open does not work during a turn'));
      expect((core.log.sessionId, _logs(h)), (old, 1));
    });

    test('outside a command of the extension', () async {
      final h = Harness.create();
      final core = await h.core(
        extensions: [_opener(h, '', more: 'den.key("alt+g", function() den.session.open({}) end)')],
      );
      final error = core.messages.firstWhere((m) => m['type'] == 'error');

      core.send({'type': 'key', 'key': 'alt+g'});

      expect((await error)['message'], contains('works only in a command that the user runs'));
      expect(_logs(h), 1);
    });

    test('a second time in one command', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_opener(h, 'den.session.open({}) den.session.open({})')]);

      expect(_errors(await _run(core, 'go')).single, contains('a command opens one session'));
      expect(_logs(h), 2);
    });

    test('in a command that is the first prompt, so sessions never open each other', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_opener(h, 'den.session.open({ prompt = "/go" })')]);

      expect(_errors(await _run(core, 'go')).single, contains('works only in a command that the user runs'));
      expect(_logs(h), 2);
    });
  });

  test('a task that the command left behind opens its session before other work goes on', () async {
    final h = Harness.create(context: false);
    final core = await h.core(
      extensions: [_talk(h), _opener(h, 'den.task(function() den.session.open({ model = "talk/small" }) end)')],
      provider: 'talk',
    );
    final old = core.log;
    final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');

    core.send({'type': 'command', 'name': 'go'});
    core.send({'type': 'prompt', 'text': 'next'});
    await end;

    expect(core.log.sessionId, isNot(old.sessionId));
    expect(core.log.entries.map((e) => e['type']), containsAllInOrder(['user', 'assistant']));
    expect(old.entries.map((e) => e['type']), isNot(contains('assistant')));
  });

  group('the first prompt', () {
    test('runs /skill:<name> as if the user typed it', () async {
      final h = Harness.create(context: false);
      File('${h.workDir}/.agents/skills/tdd/SKILL.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('---\nname: tdd\ndescription: Tests first\n---\nWrite the test first.\n');
      final body = 'den.session.open({ prompt = "/skill:tdd " .. text, message = "Spec: #1", label = "flow build" })';
      final core = await h.core(extensions: [_talk(h), _opener(h, body)], provider: 'talk');
      final old = core.log.sessionId;

      final seen = await _run(core, 'go', 'the footer');

      expect(_errors(seen), isEmpty);
      expect(core.log.sessionId, isNot(old));
      final prompts = seen.where((m) => m['type'] == 'prompt').toList();
      expect(prompts.first, allOf(containsPair('label', '/skill:tdd the footer'), containsPair('from', 'skills')));
      expect(prompts.last, allOf(containsPair('label', 'flow build'), containsPair('from', 'opener')));
      expect(_reply(seen), allOf(contains('Write the test first.'), endsWith('the footer + Spec: #1')));
      expect(seen.where((m) => m['type'] == 'command_end').single, containsPair('name', 'go'));
    });

    test('comes before what the user sent meanwhile', () async {
      final h = Harness.create(context: false);
      final core = await h.core(
        extensions: [_talk(h), _opener(h, 'den.session.open({ prompt = "first", message = "more" })')],
        provider: 'talk',
      );
      var turns = 0;
      final done = core.messages.firstWhere((m) => m['type'] == 'turn_end' && ++turns == 2);

      core
        ..send({'type': 'command', 'name': 'go'})
        ..send({'type': 'prompt', 'text': 'second'});
      await done;

      final texts = [
        for (final e in core.log.entries)
          if (const ['user', 'message'].contains(e['type'])) (e['data'] as Map)['text'],
      ];
      expect(texts, ['first', 'more', 'second']);
    });

    test('goes through the prompt handlers, and /tree can edit it', () async {
      final h = Harness.create(context: false);
      final adds = h.extension('adds', 'den.on("prompt", function(event) return event.text .. " (path)" end)');
      final core = await h.core(
        extensions: [_talk(h), adds, _opener(h, 'den.session.open({ prompt = text })')],
        provider: 'talk',
      );

      expect(_reply(await _run(core, 'go', 'see [Image #1]')), endsWith(': see [Image #1] (path)'));
      final tree = core.messages.firstWhere((m) => m['type'] == 'tree');
      core.send({'type': 'tree'});
      final node = ((await tree)['nodes'] as List).first as Map;
      expect((node['kind'], node['text']), ('prompt', 'see [Image #1]'));
    });

    test('is the message when there is no other', () async {
      final h = Harness.create(context: false);
      final core = await h.core(
        extensions: [_talk(h), _opener(h, 'den.session.open({ message = "Review it", label = "flow review" })')],
        provider: 'talk',
      );

      final seen = await _run(core, 'go');

      expect(_reply(seen), endsWith(': Review it'));
      final sent = seen.singleWhere((m) => m['type'] == 'prompt');
      expect(sent, allOf(containsPair('label', 'flow review'), containsPair('from', 'opener')));
    });

    test('is not sent when the command fails after it opened the session', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_opener(h, 'den.session.open({ prompt = "hi" }) error("no", 0)')]);

      final seen = await _run(core, 'go');

      expect(_errors(seen).single, contains('no'));
      expect(seen.map((m) => m['type']), isNot(contains('prompt')));
    });
  });

  test('den -p waits for the turn in the new session', () async {
    final h = Harness.create(context: false)
      ..script([
        {'text': 'Built.'},
      ]);
    final opener = _opener(h, 'den.session.open({ prompt = text })');

    final (code, out, err) = await h.cli(['--provider', 'echo', '-e', opener, '-p', '/go build it']);

    expect((code, out), (0, 'Built.\n'), reason: err);
  });

  test('the TUI shows the prompt as one of the user, and the message as a closed block', () async {
    final h = Harness.create(context: false);
    final body = 'den.session.open({ prompt = text, message = "Spec: one", label = "flow build" })';
    final core = await h.core(extensions: [_talk(h), _opener(h, body)], provider: 'talk');
    await testNocterm('opened', (tester) async {
      Future<void> show() =>
          tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: {...core.info, 'loaded': null}));
      await show();
      await tester.enterText('/go fix the footer');
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      await tester.sendEnter();
      await end;
      await tester.pump();

      final lines = [for (final line in tester.terminalState.getText().split('\n')) line.trim()];
      expect(lines.where((line) => line.endsWith('fix the footer')), hasLength(1));
      expect(lines.where((line) => line.contains('▸ flow build')), hasLength(1));
      expect(lines.where((line) => line.contains('▸ opener')), isEmpty);
    });
  });
}
