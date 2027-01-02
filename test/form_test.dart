import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'support/harness.dart';

/// The command /ask shows [form], a Lua table, and returns what den.ui.form gives as JSON.
String _ask(String form) => 'den.command("ask", function() return den.json.encode(den.ui.form($form)) end)';

const _color = '''
  { title = "Paint", questions = { { id = "color", prompt = "Which color?", options = {
    { value = "red", label = "Red", description = "Warm", recommended = true },
    { value = "blue" },
  } } } }
''';

Future<Map<String, Object?>> _next(Core core, String type) =>
    core.messages.firstWhere((m) => m['type'] == type).timeout(const Duration(seconds: 10));

/// Runs /ask and returns its form.
Future<Map<String, Object?>> _open(Core core) {
  final form = _next(core, 'form');
  core.send({'type': 'command', 'name': 'ask'});
  return form;
}

/// Sends [answer] to the form [id] and returns the text of the `command_end` that follows.
Future<Object?> _answer(Core core, Object? id, Map<String, Object?> answer) async {
  final end = _next(core, 'command_end');
  core.send({'type': 'form_answer', 'id': id, ...answer});
  return (await end)['text'];
}

void main() {
  Future<Core> start(String source, {Harness? harness, List<String> capabilities = const []}) {
    final h = harness ?? Harness.create();
    return h.core(extensions: [h.extension('asker', source, capabilities: capabilities)], forms: true);
  }

  test('a form goes to the client with an id, and the answer with that id to the extension', () async {
    final core = await start(_ask(_color));
    final form = await _open(core);
    expect(form, {
      'type': 'form',
      'id': isA<String>(),
      'from': 'asker',
      'title': 'Paint',
      'questions': [
        {
          'id': 'color',
          'prompt': 'Which color?',
          'options': [
            {'value': 'red', 'label': 'Red', 'description': 'Warm', 'recommended': true},
            {'value': 'blue', 'label': 'blue'},
          ],
        },
      ],
    });

    final closed = _next(core, 'form_closed');
    final text = await _answer(core, form['id'], {
      'action': 'submit',
      'answers': {
        'color': {
          'values': ['blue'],
        },
      },
    });
    expect(text, '{"action":"submit","answers":{"color":{"values":["blue"]}}}');
    expect((await closed)['id'], form['id']);
  });

  test('own text, notes, images and a clarification stand apart from the chosen options', () async {
    final h = Harness.create();
    File('${h.workDir}/b.png').writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
    final core = await start(
      harness: h,
      capabilities: ['fs'],
      _ask('''
        { questions = {
          { id = "a", label = "First", prompt = "One\\nTwo", multiple = true, options = {
            { value = "x", label = "X", preview = { text = "a drawing", image = "gone.png" } },
            { value = "y", preview = { text = "text" } },
          } },
          { id = "b", prompt = "B?", options = { { value = "x" } } },
          { id = "c", prompt = "C?", options = { { value = "x" } } },
          { id = "d", prompt = "D?", options = { { value = "x" } } },
        } }
      '''),
    );
    final form = await _open(core);
    expect((form['questions'] as List).first, {
      'id': 'a',
      'label': 'First',
      'prompt': 'One\nTwo',
      'multiple': true,
      'options': [
        {
          'value': 'x',
          'label': 'X',
          'preview': {'text': 'a drawing', 'image': '${h.workDir}${Platform.pathSeparator}gone.png'},
        },
        {
          'value': 'y',
          'label': 'y',
          'preview': {'text': 'text'},
        },
      ],
    });

    final answers = {
      'a': {
        'values': ['y', 'x'],
        'own': {'text': 'and z'},
        'note': {'text': 'why?'},
        'option_notes': {
          'x': {'text': 'not sure'},
        },
      },
      'b': {
        'values': <String>[],
        'own': {
          'images': [
            {'path': 'b.png'},
            {'path': '${h.workDir}/b.png', 'mark': '[Image #1]'},
          ],
        },
      },
    };
    final text = await _answer(core, form['id'], {
      'action': 'submit',
      'clarify': true,
      'answers': {
        ...answers,
        // Nothing in it: the question has no answer.
        'c': {
          'values': <String>[],
          'own': {'text': ' '},
        },
      },
    });
    expect(jsonDecode('$text'), {'action': 'submit', 'clarify': true, 'answers': answers});
  });

  test('a form can be submitted without an answer, declined, or cancelled', () async {
    final core = await start(_ask(_color));
    final ends = {
      'submit': {'action': 'submit', 'answers': <String, Object?>{}},
      'decline': {'action': 'decline'},
      'cancel': {'action': 'cancel'},
    };
    for (final MapEntry(key: action, value: result) in ends.entries) {
      final form = await _open(core);
      expect(jsonDecode('${await _answer(core, form['id'], {'action': action})}'), result);
    }
  });

  test('an answer that does not fit gives an error, and the form stays open', () async {
    final core = await start(_ask(_color));
    final form = await _open(core);
    Map<String, Object?> choose(String question, List<Object?> values) => {
      'action': 'submit',
      'answers': {
        question: {'values': values},
      },
    };
    final wrong = {
      'answers.size: the form has no such question': choose('size', ['red']),
      'answers.color: the question has no option "green"': choose('color', ['green']),
      'answers.color: choose one option': choose('color', ['red', 'blue']),
      'answers.color.values[0] must be a string': choose('color', [1]),
      'action must be submit or decline or cancel': {'action': 'accept'},
    };
    for (final MapEntry(key: problem, value: answer) in wrong.entries) {
      final error = _next(core, 'error');
      core.send({'type': 'form_answer', 'id': form['id'], ...answer});
      expect((await error)['message'], 'client message form_answer: $problem');
    }
    expect(await _answer(core, form['id'], choose('color', ['red'])), contains('"red"'));
  });

  test(
    'an image of an answer that is gone, too large or no image gives an error that names it, and the form stays open',
    () async {
      final h = Harness.create();
      final core = await start(_ask(_color), harness: h);
      final form = await _open(core);
      final image = File('${h.workDir}/a.png');
      Map<String, Object?> withImage(String field) {
        final words = {
          'images': [
            {'path': image.path},
          ],
        };
        return {
          'action': 'submit',
          'answers': {
            'color': {
              field: field == 'option_notes' ? {'red': words} : words,
            },
          },
        };
      }

      for (final field in ['own', 'note', 'option_notes']) {
        for (final (problem, write) in <(String, void Function()?)>[
          ('the file does not exist', null),
          ('it is no PNG, JPEG, GIF or WebP image', () => image.writeAsStringSync('text')),
          (
            'it is larger than 50 MB',
            () =>
                (image.openSync(mode: FileMode.write)
                      ..writeFromSync(img.encodePng(img.Image(width: 8, height: 8)))
                      ..truncateSync(51 * 1024 * 1024))
                    .closeSync(),
          ),
        ]) {
          write?.call();
          final error = _next(core, 'error');
          core.send({'type': 'form_answer', 'id': form['id'], ...withImage(field)});
          expect(
            (await error)['message'],
            'client message form_answer: answers.color: cannot take the image ${image.path}: $problem; remove it or add it again',
          );
          if (image.existsSync()) image.deleteSync();
        }
      }

      image.writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));
      expect(await _answer(core, form['id'], withImage('own')), contains('"images"'));
    },
  );

  test('the text of a preview keeps the shape of a drawing, without control characters', () async {
    final core = await start(
      _ask(r'''{ questions = { { id = "q", prompt = "Q?", options = {
        { value = "x", preview = { text = "\n  \n   /\\\r\n\27[31m  /  \\\n\tx\n\n" } },
      } } } }'''),
    );
    final question = ((await _open(core))['questions'] as List).single as Map;
    final option = (question['options'] as List).single as Map;
    expect((option['preview'] as Map)['text'], '   /\\\n[31m  /  \\\n\tx');
  });

  test('the client reads the image of a preview, so it needs fs, and fs:cwd keeps it in the directory', () async {
    for (final (capabilities, problem) in [
      (<String>[], 'asker: the image of a preview needs the "fs" capability'),
      (['fs:cwd'], '../x.png is outside the working directory'),
    ]) {
      final core = await start(
        capabilities: capabilities,
        _ask('''{ questions = { { id = "q", prompt = "Q?", options = {
          { value = "x", preview = { text = "X", image = "../x.png" } },
        } } } }'''),
      );
      final error = _next(core, 'error');
      core.send({'type': 'command', 'name': 'ask'});
      expect((await error)['message'], contains('den.ui.form: $problem'));
    }
  });

  test('a wrong form is an error of the extension', () async {
    String question(String fields) => '{ questions = { { id = "q", prompt = "Q?", $fields } } }';
    final wrong = {
      '{}': 'questions must be a list',
      '{ questions = {} }': 'the form needs a question',
      '{ questions = {}, secret = true }': 'the form has an unknown field "secret"',
      question('options = {}'): 'a question needs an option',
      question('type = "secret", options = {}'): 'a question has an unknown field "type"',
      question('options = { { label = "X" } }'): 'an option needs a value',
      question('options = { { value = "x" }, { value = "x" } }'): 'two options have the value "x"',
      question('options = { { value = "x", preview = { image = "x.png" } } }'): 'a preview needs a text',
      '{ questions = { { id = "q", options = { { value = "x" } } } } }': 'a question needs a prompt',
    };
    final core = await start('''
      den.command("ask", function()
        local problems = {}
        for i, form in ipairs({ ${wrong.keys.join(', ')} }) do
          local _, problem = pcall(den.ui.form, form)
          problems[i] = problem
        end
        return den.json.encode(problems)
      end)
    ''');
    final end = _next(core, 'command_end');
    core.send({'type': 'command', 'name': 'ask'});
    final problems = (jsonDecode('${(await end)['text']}') as List).cast<String>();
    expect(problems, [for (final problem in wrong.values) contains('den.ui.form: $problem')]);
  });

  test('without forms, an extension knows it while it loads, and a call gives a clear error', () async {
    final h = Harness.create();
    final ext = h.extension('asker', '''
      if den.ui.shows_forms() then den.tool({ name = "ask_user", run = function() end }) end
      den.command("ask", function() den.ui.form($_color) end)
    ''');
    final without = await h.core(extensions: [ext], interactive: true);
    expect(without.registry.tools, isNot(contains('ask_user')));
    final error = _next(without, 'error');
    without.send({'type': 'command', 'name': 'ask'});
    expect(
      (await error)['message'],
      endsWith('den.ui.form: this client cannot show forms; ask den.ui.shows_forms() first'),
    );

    final withForms = await h.core(extensions: [ext], forms: true);
    expect(withForms.registry.tools, contains('ask_user'));
  });

  group('den closes an open form', () {
    /// A core whose model calls the tool `ask`, which shows a form and gives the model what came back.
    Future<(Core, Harness)> inTurn() async {
      final h = Harness.create(context: false)
        ..script([
          {
            'text': '',
            'tool_calls': [
              {'id': 'c1', 'name': 'ask', 'input': <String, Object?>{}},
            ],
          },
          {'text': 'Done.'},
        ]);
      const tool = 'den.tool({ name = "ask", run = function() return den.json.encode(den.ui.form($_color)) end })';
      return (await start(tool, harness: h), h);
    }

    Object? resultOf(Harness h) => (h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map)['content'];

    Future<Map<String, Object?>> ask(Core core) {
      final form = _next(core, 'form');
      core.send({'type': 'prompt', 'text': 'go'});
      return form;
    }

    test('after the turn was cancelled, and ignores a late answer', () async {
      final (core, h) = await inTurn();
      final form = await ask(core);
      final (closed, end) = (_next(core, 'form_closed'), _next(core, 'turn_end'));
      core.send({'type': 'cancel'});
      expect((await closed)['id'], form['id']);
      await end;
      expect(jsonDecode('${resultOf(h)}'), {'action': 'cancel', 'closed': true, 'reason': 'cancelled'});

      final before = h.entries.length;
      core.send({'type': 'form_answer', 'id': form['id'], 'action': 'submit'});
      await pumpEventQueue();
      expect(h.entries, hasLength(before));
    });

    for (final (name, end) in [
      ('the exit', (Core core) => core.close()),
      ('a signal', (Core core) => core.terminate()),
    ]) {
      test('at $name, which stops the turn that waits for it', () async {
        final (core, h) = await inTurn();
        await ask(core);
        await end(core).timeout(const Duration(seconds: 10));
        expect(jsonDecode('${resultOf(h)}'), {'action': 'cancel', 'closed': true, 'reason': 'exit'});
        expect((h.entries.last['data'] as Map)['message'], 'cancelled');
      });
    }

    test('and tells a form in the background why', () async {
      final h = Harness.create(context: false)
        ..script([
          for (var i = 0; i < 2; i++) {'text': 'Hi.'},
        ]);
      final ext = h.extension('asker', '''
        den.command("ask", function()
          den.ui.form($_color, { background = function(result) den.record({ why = result.reason }) end })
        end)
      ''');
      final core = await h.core(extensions: [ext], forms: true, backgroundForms: true);
      for (final text in ['one', 'two']) {
        final end = _next(core, 'turn_end');
        core.send({'type': 'prompt', 'text': text});
        await end;
      }
      final first = core.log.path.firstWhere((e) => e['type'] == 'assistant')['id'];
      const reload = {'type': 'command', 'name': 'reload'};
      const session = {'type': 'command', 'name': 'new'};
      for (final (message, why) in [
        (reload, 'reload'),
        ({'type': 'tree', 'go': first}, 'session'),
        (session, 'session'),
      ]) {
        final log = core.log.file;
        await _open(core);
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] != 'ask');
        core.send(message);
        await end.timeout(const Duration(seconds: 10));
        final records = log
            .readAsLinesSync()
            .map((line) => jsonDecode(line) as Map)
            .where((e) => e['type'] == 'record');
        expect((records.last['data'] as Map)['data'], {'why': why}, reason: '$message');
      }
    });

    test('when the user cancels it, which stops the turn; after a decline the agent goes on', () async {
      for (final (action, last) in [('cancel', ''), ('decline', 'Done.')]) {
        final (core, h) = await inTurn();
        final form = await ask(core);
        final end = _next(core, 'turn_end');
        core.send({'type': 'form_answer', 'id': form['id'], 'action': action});
        expect((await end)['text'], last);
        expect(jsonDecode('${resultOf(h)}'), {'action': action});
      }
    });

    test('after a change of the session and a reload; a client that joins gets the open form', () async {
      final core = await start('den.on("session_start", function() den.task(function() den.ui.form($_color) end) end)');
      Future<Object?> openForm() async {
        while (true) {
          final session = _next(core, 'session');
          core.send({'type': 'session'});
          if ((await session)['forms'] case [final Map<Object?, Object?> form]) return form['id'];
        }
      }

      for (final name in ['new', 'reload']) {
        final id = await openForm();
        final (closed, end) = (_next(core, 'form_closed'), _next(core, 'command_end'));
        core.send({'type': 'command', 'name': name});
        expect((await closed)['id'], id, reason: name);
        await end;
        expect(await openForm(), isNot(id), reason: name);
      }
    });

    test('of a stop handler too, so a change of the session does not wait for it', () async {
      final h = Harness.create()
        ..script([
          {'text': 'Hi.'},
        ]);
      final ext = h.extension(
        'asker',
        '''
        den.on("stop", function() den.ui.form($_color) end)
        den.command("open", function() den.session.open({}) end)
      ''',
        capabilities: ['session.open'],
      );
      final core = await h.core(extensions: [ext], forms: true);
      for (final name in ['new', 'open']) {
        h.script([
          {'text': 'Hi.'},
          {'text': 'Hi.'},
        ]);
        await ask(core);
        final end = _next(core, 'command_end');
        core.send({'type': 'command', 'name': name});
        expect((await end)['failed'], isNull, reason: name);
      }
    });
  });
}
