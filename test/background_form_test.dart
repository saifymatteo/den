import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _form = '{ questions = { { id = "color", prompt = "Which color?", options = { { value = "red" } } } } }';

/// The tool and the command `ask` open a form in the background. Its answer goes to the model; a decline and a cancel
/// start no turn.
const _asker =
    '''
  local function ask()
    den.ui.form($_form, { background = function(result)
      if result.closed then return end
      den.prompt("answer: " .. result.action, { record = {}, starts_turn = result.action == "submit" })
    end })
  end
  den.tool({ name = "ask", run = function() ask() return "asked" end })
  den.tool({ name = "slow", run = function() den.ui.status("slow", "runs") den.sleep(300) return "slept" end })
  den.command("ask", ask)
''';

Map<String, Object?> _call(String tool) => {
  'text': '',
  'tool_calls': [
    {'name': tool, 'input': <String, Object?>{}},
  ],
};

Future<Map<String, Object?>> _next(Core core, String type) =>
    core.messages.firstWhere((m) => m['type'] == type).timeout(const Duration(seconds: 10));

Future<Map<String, Object?>> _run(Core core, String command, [String args = '']) {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == command);
  core.send({'type': 'command', 'name': command, 'args': args});
  return end.timeout(const Duration(seconds: 10));
}

void main() {
  late Harness h;
  setUp(() => h = Harness.create(context: false));

  Future<Core> start({bool backgroundForms = true}) => h.core(
    extensions: [
      h.extension('asker', _asker, capabilities: ['prompt']),
    ],
    forms: true,
    backgroundForms: backgroundForms,
  );

  List<Object?> prompts(Core core) => [
    for (final entry in core.log.path)
      if (entry['type'] == 'user') (entry['data'] as Map)['text'],
  ];

  test('the call returns at once, the turn ends, and an answer starts the next one', () async {
    h.script([
      _call('ask'),
      {'text': 'Going on.'},
      {'text': 'Red then.'},
    ]);
    final core = await start();
    final (opened, end) = (_next(core, 'form'), _next(core, 'turn_end'));
    core.send({'type': 'prompt', 'text': 'go'});
    final form = await opened;
    expect(form['background'], true);
    expect((await end)['text'], 'Going on.');
    expect((core.info['forms'] as List).single, containsPair('id', form['id']));

    final (prompt, next) = (_next(core, 'prompt'), _next(core, 'turn_end'));
    core.send({'type': 'form_answer', 'id': form['id'], 'action': 'submit'});
    expect(await prompt, {'type': 'prompt', 'text': 'answer: submit', 'from': 'asker', 'steered': false});
    expect((await next)['text'], 'Red then.');
  });

  for (final action in ['submit', 'cancel']) {
    test('$action during a turn stops nothing, and joins the turn also before a command that waits', () async {
      h.script([
        _call('ask'),
        _call('slow'),
        {'text': 'Done.'},
      ]);
      final core = await start();
      final (opened, slow) = (_next(core, 'form'), _next(core, 'status'));
      final end = _next(core, 'turn_end');
      core.send({'type': 'prompt', 'text': 'go'});
      final form = await opened;
      await slow;
      final renamed = _run(core, 'name', 'later');
      core.send({'type': 'form_answer', 'id': form['id'], 'action': action});
      expect((await end)['text'], 'Done.');
      await renamed;
      expect(prompts(core), ['go', 'answer: $action']);
    });
  }

  test('a cancelled turn leaves the form open', () async {
    h.script([_call('ask'), _call('slow')]);
    final core = await start();
    final (slow, end) = (_next(core, 'status'), _next(core, 'turn_end'));
    core.send({'type': 'prompt', 'text': 'go'});
    await slow;
    core.send({'type': 'cancel'});
    await end;
    expect(core.info['forms'], hasLength(1));
  });

  test('a /tree whose summary fails leaves the form open, and one that works closes it', () async {
    final ext = h.extension(
      'asker',
      '''
      $_asker
      local broken = true
      den.provider({ name = "flaky", context_window = 100000, stream = function(request, emit)
        if request.purpose == "compact" and broken then
          broken = false
          error("no summary", 0)
        end
        emit({ type = "text", text = "Hi." })
      end })
      den.on("branch", function() den.ui.status("branch", "moved") end)
    ''',
      capabilities: ['prompt'],
    );
    final core = await h.core(extensions: [ext], provider: 'flaky', forms: true, backgroundForms: true);
    for (final text in ['one', 'two']) {
      final end = _next(core, 'turn_end');
      core.send({'type': 'prompt', 'text': text});
      await end;
    }
    final target = core.log.path.firstWhere((e) => e['type'] == 'assistant')['id'];
    final opened = _next(core, 'form');
    await _run(core, 'ask');
    final id = (await opened)['id'];
    final seen = <Map<String, Object?>>[];
    core.messages.listen(seen.add);
    Future<void> go() {
      final end = _next(core, 'command_end');
      core.send({'type': 'tree', 'go': target, 'summarize': true});
      return end;
    }

    await go();
    expect(seen.where((m) => m['type'] == 'error').single['message'], contains('no summary'));
    expect(seen.map((m) => m['type']), isNot(anyOf(contains('form_closed'), contains('status'))));
    expect((core.info['forms'] as List).single, containsPair('id', id));

    await go();
    expect(seen.where((m) => m['type'] == 'form_closed').single['id'], id);
    expect(seen.map((m) => m['type']), contains('status'));
    expect(core.info['forms'], isEmpty);
  });

  test('a change of the session waits for an answer that was just given, so it stays in its session', () async {
    final ext = h.extension('asker', '''
      den.command("ask", function()
        den.ui.form($_form, { background = function(result)
          den.sleep(50)
          den.record({ action = result.action, closed = result.closed })
        end })
      end)
    ''');
    final core = await h.core(extensions: [ext], forms: true, backgroundForms: true);
    List<Object?> recorded() => [
      for (final e in core.log.entries)
        if (e['type'] == 'record') (e['data'] as Map)['data'],
    ];
    final opened = _next(core, 'form');
    await _run(core, 'ask');
    final old = core.log.file;
    core.send({'type': 'form_answer', 'id': (await opened)['id'], 'action': 'submit'});
    await _run(core, 'new');
    expect(recorded(), isEmpty);
    expect(old.readAsStringSync(), contains('"data":{"action":"submit"}'));
  });

  test('a client without background forms: the extension knows it, and a call gives an error', () async {
    final core = await start(backgroundForms: false);
    final error = _next(core, 'error');
    await _run(core, 'ask');
    expect((await error)['message'], endsWith('den.ui.form: this client cannot show forms in the background'));

    for (final background in [false, true]) {
      final ext = h.extension('knows', '''
        den.command("knows", function()
          return tostring(den.ui.shows_forms()) .. " " .. tostring(den.ui.shows_forms({ background = true }))
        end)
      ''');
      final core = await h.core(extensions: [ext], forms: true, backgroundForms: background);
      expect((await _run(core, 'knows'))['text'], 'true $background');
    }
  });

  test('a wrong form in the background is an error of the call', () async {
    final ext = h.extension('wrong', '''
      den.command("ask", function() den.ui.form({ questions = {} }, { background = function() end }) end)
      den.command("text", function() den.ui.form($_form, { background = true }) end)
    ''');
    final core = await h.core(extensions: [ext], forms: true, backgroundForms: true);
    for (final (name, problem) in [('ask', 'the form needs a question'), ('text', 'background must be a function')]) {
      final error = _next(core, 'error');
      await _run(core, name);
      expect((await error)['message'], endsWith('den.ui.form: $problem'));
    }
    expect(core.info['forms'], isEmpty);
  });
}
