import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Two providers that answer with their own name, and a `model` handler that
/// records each event in a status item.
const _providers = r'''
  for _, name in ipairs({ "first", "second" }) do
    den.provider({ name = name, context_window = 1000, stream = function(request, emit)
      emit({ type = "text", text = name .. " " .. tostring(request.model) })
    end })
  end
  den.on("model", function(e)
    den.ui.status("seen", e.provider .. " " .. tostring(e.model) .. " " .. e.level)
  end)
''';

/// A provider `big` with two listed models and a 1,000,000 token window, a
/// provider `small` that lists one 60 token model, and `bare` with no list.
/// `small` and `bare` answer with the JSON of the messages they get; a summary
/// request gets `SUMMARY`.
const _listed = r'''
  den.provider({ name = "big", context_window = 1000000,
    models = function() return { { id = "big-1", name = "Big One", context_window = 1000000 }, { id = "big-2" } } end,
    stream = function(request, emit)
      emit({ type = "text", text = "a long answer from the big model, " .. string.rep("word ", 20) })
    end })
  local function mirror(request, emit)
    if request.purpose == "compact" then return emit({ type = "text", text = "SUMMARY" }) end
    emit({ type = "text", text = den.json.encode(request.messages) })
  end
  den.provider({ name = "small", context_window = 1000000,
    models = function() return { { id = "tiny", context_window = 60 } } end, stream = mirror })
  den.provider({ name = "bare", context_window = 1000000, stream = mirror })
''';

/// Asks the core for the models of every provider.
Future<List<Object?>> _models(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
  core.send({'type': 'models'});
  return (await reply)['models'] as List<Object?>;
}

Future<String?> _ask(Core core, String prompt) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': prompt});
  return (await end)['text'] as String?;
}

void main() {
  test('a model message switches the provider and the model from the next turn', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    expect(await _ask(core, 'one'), 'first nil');
    final told = core.messages.firstWhere((m) => m['type'] == 'model');

    core.send({'type': 'model', 'provider': 'second', 'model': 'big'});

    expect(await told, {'type': 'model', 'provider': 'second', 'model': 'big', 'level': 'medium'});
    expect(await _ask(core, 'two'), 'second big');
    expect(core.info['provider'], 'second');
    expect(core.info['status'], {'seen': 'second big medium'});
    expect(h.entries.where((e) => e['type'] == 'model').single['data'], {
      'provider': 'second',
      'model': 'big',
      'level': 'medium',
    });
  });

  test('a level change also fires the model event', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    final seen = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'seen');

    core.send({'type': 'level', 'level': 'high'});

    expect((await seen)['text'], 'first nil high');
  });

  test('an unknown provider is an error and changes nothing', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    core.send({'type': 'model', 'provider': 'nope'});

    expect((await error)['message'], contains('nope'));
    expect(core.info['provider'], 'first');
    expect(h.entries.where((e) => e['type'] == 'model'), isEmpty);
  });

  test('a models message lists the models of every provider; a provider without a list gives its default', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'big', extensions: [h.extension('listed', _listed)]);

    final models = await _models(core);

    expect(models.where((m) => const {'big', 'small', 'bare'}.contains((m as Map)['provider'])), [
      {'provider': 'big', 'model': 'big-1', 'name': 'Big One', 'context_window': 1000000},
      {'provider': 'big', 'model': 'big-2'},
      {'provider': 'small', 'model': 'tiny', 'context_window': 60},
      {'provider': 'bare', 'model': null},
    ]);
  });

  test('providers list their models at the same time; a slow one holds up no other, and is asked once', () async {
    final h = Harness.create();
    final ext = h.extension('lists', '''
      local asked, open = 0, false
      local function none() end
      den.provider({ name = "slow", context_window = 1000, stream = none, models = function()
        asked = asked + 1
        while not open do den.sleep(1) end
        return { { id = "s" .. asked } }
      end })
      den.provider({ name = "broken", context_window = 1000, stream = none, models = function() error("no list", 0) end })
      den.provider({ name = "fast", context_window = 1000, stream = none, models = function() return { { id = "f" } } end })
      den.command("open", function() open = true end)
    ''');
    final core = await h.core(extensions: [ext]);
    final errors = <Object?>[];
    core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add(m['message']));
    bool only(Map<String, Object?> m, String name) => m['type'] == 'models' && '${m['loading']}' == '[$name]';
    final waiting = core.messages.firstWhere((m) => only(m, 'slow'));
    final first = core.messages.firstWhere((m) => m['type'] == 'models');
    core.send({'type': 'models'});
    expect((await first)['loading'], containsAll(['slow', 'broken', 'fast']));
    final early = (await waiting)['models'] as List;
    expect(early, contains(equals({'provider': 'fast', 'model': 'f'})));
    expect(early, contains(equals({'provider': 'broken', 'model': null})));
    expect(errors, contains(contains('provider broken: cannot list its models: no list')));

    // Asks a second time while the first request still runs.
    final all = _models(core);
    core.send({'type': 'command', 'name': 'open'});
    expect((await all).where((m) => (m as Map)['provider'] == 'slow'), [
      {'provider': 'slow', 'model': 's1'},
    ]);
  });

  test('a provider whose list hangs does not hold the next prompt', () async {
    final h = Harness.create();
    final ext = h.extension('hangs', '''
      den.provider({ name = "hangs", context_window = 1000, models = function() den.sleep(60000) end,
        stream = function(_, emit) emit({ type = "text", text = "Hi." }) end })
    ''');
    final core = await h.core(extensions: [ext]);
    core.send({'type': 'model', 'provider': 'hangs', 'model': 'm'});

    expect(await _ask(core, 'x').timeout(const Duration(seconds: 15)), 'Hi.');
  });

  test('the second provider gets the full neutral history the first one wrote', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'thinking': 'Let me look.',
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core(extensions: [h.extension('listed', _listed)]);
    await _ask(core, 'read a.txt');

    core.send({'type': 'model', 'provider': 'bare'});
    final got = jsonDecode((await _ask(core, 'next'))!);

    expect(got, deriveHistory(h.entries.sublist(0, h.entries.length - 1)));
    expect(jsonEncode(got), isNot(contains('Let me look')));
    expect((got as List).map((m) => (m as Map)['role']), ['user', 'assistant', 'tool', 'assistant', 'user']);
  });

  test('a switch to a smaller window updates the meter and compacts before the next turn', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'big', extensions: [h.extension('listed', _listed)]);
    await _ask(core, 'one');
    await _ask(core, 'two');
    final meter = core.messages.firstWhere((m) => m['type'] == 'meter');

    core.send({'type': 'model', 'provider': 'small', 'model': 'tiny'});

    expect((await meter)['limit'], 60);
    final got = (await _ask(core, 'three'))!;
    expect(h.entries.where((e) => e['type'] == 'compact'), hasLength(1));
    expect(got, contains('SUMMARY'));
    expect(got, isNot(contains('a long answer')));
  });

  test('a resumed session continues on the provider of its last model entry', () async {
    final h = Harness.create();
    final old = await h.core(provider: 'big', extensions: [h.extension('listed', _listed)]);
    await _ask(old, 'one');
    old.send({'type': 'model', 'provider': 'bare'});
    await _ask(old, 'two');
    await old.close();

    final core = await h.core(provider: 'big', extensions: [h.extension('listed', _listed)], resume: old.log.sessionId);

    expect(core.info['provider'], 'bare');
    expect(await _ask(core, 'three'), startsWith('[{"role":"user"'));
  });

  /// `wide` registers 60 tokens. Its replies report 1,000,000, and with [listed] its model list does too.
  String wide({bool reports = true, bool listed = false}) =>
      '''
    den.provider({ name = "wide", context_window = 60,
      ${listed ? 'models = function() return { { id = "w", context_window = 1000000 } } end,' : ''}
      stream = function(request, emit)
        if request.purpose == "compact" then return emit({ type = "text", text = "SUMMARY" }) end
        emit({ type = "text", text = "ok" })
        emit({ type = "usage", input = 50, output = 5, ${reports ? 'context_window = 1000000' : ''} })
      end })
  ''';
  Iterable<Object?> windows(Harness h) =>
      h.entries.where((e) => e['type'] == 'model').map((e) => (e['data'] as Map)['context_window']);

  test('a resumed session keeps the context window that a reply reported', () async {
    final h = Harness.create();
    final exts = [h.extension('wide', wide())];
    final old = await h.core(provider: 'wide', model: 'w', extensions: exts);
    await _ask(old, 'one');
    await _ask(old, 'two');
    expect(windows(h), [null, 1000000], reason: 'logged once, not after each reply');
    await old.close();

    final core = await h.core(extensions: exts, resume: old.log.sessionId);
    final meter = core.messages.firstWhere((m) => m['type'] == 'meter');
    await _ask(core, 'three');

    expect((await meter)['limit'], 1000000);
    expect(h.entries.where((e) => e['type'] == 'compact'), isEmpty);
  });

  test('a resumed session without a logged window takes it from the model list before the next prompt', () async {
    final h = Harness.create();
    final exts = [h.extension('wide', wide(reports: false, listed: true))];
    final old = await h.core(provider: 'wide', model: 'w', extensions: exts);
    await _ask(old, 'one');
    expect(windows(h), [null]);
    await old.close();

    final core = await h.core(extensions: exts, resume: old.log.sessionId);
    final meter = core.messages.firstWhere((m) => m['type'] == 'meter');
    await _ask(core, 'two');

    expect((await meter)['limit'], 1000000);
    expect(windows(h), [null, 1000000]);
    expect(h.entries.where((e) => e['type'] == 'compact'), isEmpty);
  });

  test('a prompt queued behind /resume waits for the window of the model list', () async {
    final h = Harness.create();
    final exts = [h.extension('wide', wide(reports: false, listed: true))];
    final old = await h.core(provider: 'wide', model: 'w', extensions: exts);
    await _ask(old, 'one');
    final log = h.logFile;
    await old.close();
    final core = await h.core(extensions: exts);

    core.send({'type': 'command', 'name': 'resume', 'args': old.log.sessionId});
    await _ask(core, 'two');

    final types = [for (final line in log.readAsLinesSync()) (jsonDecode(line) as Map)['type']];
    expect(types.skip(types.lastIndexOf('session_start')), ['session_start', 'model', 'user', 'assistant']);
  });

  test('a resumed session whose provider is gone stays on the chosen provider with a warning', () async {
    final h = Harness.create();
    final old = await h.core(provider: 'big', extensions: [h.extension('listed', _listed)]);
    old.send({'type': 'model', 'provider': 'bare'});
    await _ask(old, 'one');
    await old.close();

    final core = await h.core(resume: old.log.sessionId);

    expect(core.info['provider'], 'echo');
    expect(core.info['warnings'], [contains('provider "bare"')]);
  });
}
