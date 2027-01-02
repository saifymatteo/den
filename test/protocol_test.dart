import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'support/harness.dart';

/// Sends [message] and returns the next message of the type [answer].
Future<Map<String, Object?>> _ask(Core core, Map<String, Object?> message, String answer) {
  final reply = core.messages.firstWhere((m) => m['type'] == answer);
  core.send(message);
  return reply.timeout(const Duration(seconds: 10));
}

void main() {
  test('the core sends each message of the protocol, and no other', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'thinking': 'Hm.',
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'stream',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
        {'text': 'Again.'},
        {'text': 'A summary.'},
      ]);
    File('${h.workDir}/a.png').writeAsBytesSync(img.encodePng(img.Image(width: 3, height: 2)));
    final ext = h.extension(
      'all',
      '''
      den.tool({ name = "stream", description = "", parameters = {}, run = function(_, call)
        call.output("part\\n")
        den.ui.image("a.png")
        return "whole"
      end })
      den.command("show", function()
        den.ui.status("s", "ready", { position = "right", color = "#112233" })
        den.ui.style({ reply = { time = false } })
        den.ui.insert("text")
        den.ui.widget("w", { title = "W", count = 1, rows = {
          { mark = "M", label = "a", cut = "end", bar = 0.5, since = 1, values = { "x", { text = "y", color = "#112233" } } },
        } })
        den.ui.list_changed("list")
      end)
      den.command("list", function()
        return { title = "L", empty = "none", actions = { { key = "enter", label = "opens", run = function() return "x" end } },
          rows = { { id = 1, group = "G", mark = "M", label = "a", cut = "end", bar = 0.5, since = 1, values = { "x" } } } }
      end)
      den.command("form", function()
        den.ui.form({ questions = { { id = "q", prompt = "Q?", options = { { value = "x" } } } } })
      end)
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(extensions: [ext], forms: true);
    final seen = <Object?>{};
    core.messages.listen((m) => seen.add(m['type']));

    await _ask(core, {'type': 'command', 'name': 'show'}, 'command_end');
    await _ask(core, {'type': 'prompt', 'text': 'one'}, 'turn_end');
    await _ask(core, {'type': 'prompt', 'text': 'two'}, 'turn_end');
    for (final name in ['compact', 'name named', 'fork', 'reload']) {
      final [command, ...args] = name.split(' ');
      await _ask(core, {'type': 'command', 'name': command, 'args': args.join()}, 'command_end');
    }
    for (final type in [
      'commands',
      'context',
      'extensions',
      'files',
      'models',
      'session',
      'sessions',
      'settings',
      'tree',
    ]) {
      await _ask(core, {'type': type}, type);
    }
    await _ask(core, {'type': 'command', 'name': 'list'}, 'command_end');
    await _ask(core, {'type': 'list', 'command': 'list'}, 'list');
    await _ask(core, {'type': 'action', 'command': 'list', 'key': 'enter', 'row': '1'}, 'list');
    final form = await _ask(core, {'type': 'command', 'name': 'form'}, 'form');
    await _ask(core, {'type': 'form_answer', 'id': form['id'], 'action': 'decline'}, 'command_end');
    await _ask(core, {'type': 'level', 'level': 'low'}, 'model');
    await _ask(core, {'type': 'widgets', 'set': <Object?>[]}, 'widget_places');
    await _ask(core, {'type': 'choices', 'command': 'show'}, 'choices');
    await _ask(core, {'type': 'take_back'}, 'taken_back');
    await _ask(core, {'type': 'key', 'key': 'nope'}, 'error');

    // `seen` gets one message at a time, so it can be behind the answers.
    await Future<void>.delayed(Duration.zero);
    // The harness checks the fields of each message.
    expect(seen, coreMessages.keys.toSet());
  });

  test('a client gets the session, with what the extensions show and the warnings, by a message', () async {
    final h = Harness.create();
    final ext = h.extension('hello', 'den.on("session_start", function() den.ui.status("hello", "ready") end)');
    final core = await h.core(extensions: [ext]);
    await _ask(core, {'type': 'command', 'name': 'name', 'args': 'my work'}, 'command_end');

    final session = await _ask(core, {'type': 'session'}, 'session');

    expect(session, allOf(containsPair('name', 'my work'), containsPair('provider', 'echo')));
    expect(session['status'], containsPair('hello', 'ready'));
    expect(session['warnings'], isEmpty);
  });

  test('a client that joins a new session later gets its entries, without records', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('noter', 'den.on("stop", function() den.record({ n = 1 }) end)');
    final core = await h.core(extensions: [ext]);
    await _ask(core, {'type': 'prompt', 'text': 'hello'}, 'turn_end');
    while (!core.log.entries.any((e) => e['type'] == 'record')) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    final joined = await _ask(core, {'type': 'session'}, 'session');
    final types = [for (final entry in joined['transcript'] as List) (entry as Map)['type']];
    expect(types, containsAllInOrder(['session_start', 'user', 'assistant']));
    expect(types, isNot(contains('record')));

    // Who gets the message of a new session sees that session from its start.
    final fresh = await _ask(core, {'type': 'command', 'name': 'new'}, 'session');
    expect(fresh, isNot(contains('transcript')));
  });

  test('the core knows each client message of the protocol', () async {
    final core = await Harness.create().core();
    final unknown = <Object?>[];
    final last = core.messages.firstWhere((m) {
      if ('${m['message']}'.startsWith('unknown client message')) unknown.add(m['message']);
      return m['message'] == 'unknown client message nope';
    });
    final slow = [
      for (final type in ['context', 'files', 'models']) core.messages.firstWhere((m) => m['type'] == type),
    ];

    for (final type in clientMessages.keys) {
      core.send({'type': type});
    }
    core.send({'type': 'nope'});
    await Future.wait([last, ...slow]);

    expect(unknown, ['unknown client message nope']);
  });

  test('a core message with an unknown, a missing or a wrong field does not fit the protocol', () {
    expect(coreMessageProblem({'type': 'meter', 'used': 1, 'limit': 2}), isNull);
    expect(coreMessageProblem({'type': 'meter', 'used': 1}), contains('limit must'));
    expect(coreMessageProblem({'type': 'meter', 'used': 1, 'limit': '2'}), contains('limit must'));
    expect(coreMessageProblem({'type': 'meter', 'used': 1, 'limit': 2, 'more': 3}), contains('more is not defined'));
    expect(coreMessageProblem({'type': 'nope'}), 'unknown core message nope');
    expect(
      coreMessageProblem({
        'type': 'commands',
        'commands': [
          {'name': 'new', 'more': 1},
        ],
      }),
      contains('commands[0].more is not defined'),
    );
  });
}
