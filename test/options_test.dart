import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';
import 'tui_test.dart' show ctrl, inputLine, pumpTui;

/// An extension with one option of each type. `/show` returns the values.
String _tuned(Harness h, {String init = ''}) {
  final dir = h.extension('tuned', '''
    local at_load = den.setting("mode")
    if at_load == "bad" then error("mode is bad") end
    den.command("show", function()
      return at_load .. " " .. den.setting("size") .. " " .. tostring(den.setting("loud")) .. " [" .. den.setting("url") .. "]"
    end)
    den.command("wrong", function() return den.setting("nope") end)
    $init
  ''');
  File('$dir/extension.json').writeAsStringSync(
    jsonEncode({
      'name': 'tuned',
      'description': 'Turns the knobs',
      'settings': {
        'mode': {
          'type': 'choice',
          'label': 'Mode',
          'choices': ['one', 'two', 'bad'],
          'default': 'one',
        },
        'size': {'type': 'number', 'label': 'Size', 'default': 5, 'min': 1, 'max': 9},
        'loud': {'type': 'bool', 'label': 'Loud', 'default': false},
        'url': {'type': 'text', 'label': 'Address', 'default': ''},
      },
    }),
  );
  return dir;
}

/// An extension with options that hold several names. `/show` returns the values of `colors` and `times`.
String _named(Harness h, {String init = ''}) {
  final dir = h.extension('named', '''
    $init
    local colors, times = den.setting("colors"), {}
    for name, number in pairs(den.setting("times")) do times[#times + 1] = name .. "=" .. number end
    table.sort(times)
    den.command("show", function() return table.concat(colors, ",") .. " / " .. table.concat(times, ",") end)
  ''');
  File('$dir/extension.json').writeAsStringSync(
    jsonEncode({
      'name': 'named',
      'settings': {
        'colors': {
          'type': 'list',
          'label': 'Colors',
          'choices': ['red', 'blue'],
          'default': ['red'],
        },
        'times': {
          'type': 'numbers',
          'label': 'Times',
          'default': {'one': 5},
          'max': 9,
        },
        'others': {'type': 'list', 'label': 'Others', 'default': <String>[], 'from': 'extensions'},
        'hosts': {
          'type': 'numbers',
          'label': 'Hosts',
          'default': {'away/': 4},
          'from': 'providers',
        },
        'plain': {'type': 'text', 'label': 'Plain', 'default': ''},
      },
    }),
  );
  return dir;
}

/// Sends [message] and returns the text of its `command_end` and the errors.
Future<(Object?, List<Object?>)> _send(Core core, Map<String, Object?> message) async {
  final errors = <Object?>[];
  final sub = core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add(m['message']));
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send(message);
  final text = (await done)['text'];
  await sub.cancel();
  return (text, errors);
}

Future<Object?> _show(Core core) async => (await _send(core, {'type': 'command', 'name': 'show'})).$1;

Map<String, Object?> _set(String extension, String key, Object? value) => {
  'type': 'settings',
  'set': [
    {'extension': extension, 'key': key, 'value': value},
  ],
};

void main() {
  Object? saved(Harness h) => (jsonDecode(File('${h.dataDir}/settings.json').readAsStringSync()) as Map)['options'];

  test('an extension gets the default, then the saved value after one reload', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    expect(await _show(core), 'one 5 false []');

    final (text, errors) = await _send(core, {
      'type': 'settings',
      'set': [
        {'extension': 'tuned', 'key': 'mode', 'value': 'two'},
        {'extension': 'tuned', 'key': 'size', 'value': 7},
      ],
    });
    expect(text, startsWith('Reloaded '));
    expect(errors, isEmpty);
    expect(await _show(core), 'two 7 false []');
    expect(saved(h), {
      'tuned': {'mode': 'two', 'size': 7},
    });

    await _send(core, _set('tuned', 'mode', 'one'));
    expect(saved(h), {
      'tuned': {'size': 7},
    }, reason: 'a default is not kept');
  });

  test('a theme saved together with an option of an extension shows at once', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    final themes = <Object?>[];
    core.messages.where((m) => m['type'] == 'theme').listen((m) => themes.add(m['theme']));
    Map<String, Object?> both(String theme, String mode) => {
      'type': 'settings',
      'set': [
        {'extension': 'den', 'key': 'theme', 'value': theme},
        {'extension': 'tuned', 'key': 'mode', 'value': mode},
      ],
    };
    await _send(core, both('nord', 'two'));
    expect(themes, ['nord']);
    await _send(core, both('dracula', 'bad'));
    expect(themes, ['nord', 'nord'], reason: 'the reload failed, so the clients get the old theme back');
  });

  test('the motion is full, and a change reaches the clients with the theme', () async {
    final h = Harness.create();
    final core = await h.core();
    expect(core.info['motion'], 'full');
    final told = core.messages.firstWhere((m) => m['type'] == 'theme');
    await _send(core, _set('den', 'motion', 'calm'));
    expect(
      await told,
      allOf(containsPair('theme', 'den'), containsPair('motion', 'calm'), containsPair('icons', false)),
    );
    expect((await h.core()).info['motion'], 'calm');
    expect((await _send(core, _set('den', 'motion', 'wild'))).$2.single, endsWith('"wild" does not fit Motion'));
  });

  test('a theme that someone wrote into the file shows after a save and after a reload', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    final themes = <Object?>[];
    core.messages.where((m) => m['type'] == 'theme').listen((m) => themes.add(m['theme']));
    void write(String theme) =>
        File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"den": {"theme": "$theme"}}}');
    write('nord');
    await _send(core, _set('den', 'level', 'high'));
    expect(themes, ['nord']);
    write('dracula');
    await _send(core, {'type': 'command', 'name': 'reload'});
    expect(themes, ['nord', 'dracula']);
  });

  test('a value that does not fit, or that the extension cannot load with, is not saved', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);

    expect((await _send(core, _set('tuned', 'size', 10))).$2.single, contains('"10" does not fit Size'));
    expect((await _send(core, _set('tuned', 'nope', 1))).$2.single, contains('no setting "nope"'));
    expect((await _send(core, _set('tuned', 'mode', 'bad'))).$2.single, contains('mode is bad'));
    expect(saved(h), isNull);
    expect(await _show(core), 'one 5 false []');
    expect((await _send(core, {'type': 'command', 'name': 'wrong'})).$2.single, contains('has no setting "nope"'));
  });

  test('a change that is only saved goes back when the extension cannot load with it', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    await _send(core, _set('tuned', 'mode', 'two'));

    core.send({..._set('tuned', 'mode', 'one'), 'apply': false});
    expect(saved(h), isNull);
    core.send({..._set('tuned', 'mode', 'bad'), 'apply': false});
    expect(saved(h), {
      'tuned': {'mode': 'bad'},
    });
    expect((await _send(core, _set('tuned', 'mode', 'bad'))).$2.single, contains('mode is bad'));
    expect(saved(h), {
      'tuned': {'mode': 'two'},
    }, reason: 'the value of before the first change');
  });

  test('a change during a reload that fails stays', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    final reloads = core.messages.firstWhere((m) => m['type'] == 'work' && m['kind'] == 'reload');
    final failed = _send(core, {
      'type': 'settings',
      'set': [
        {'extension': 'tuned', 'key': 'mode', 'value': 'bad'},
        {'extension': 'tuned', 'key': 'size', 'value': 7},
      ],
    });
    await reloads;
    core.send({..._set('tuned', 'size', 8), 'apply': false});
    expect((await failed).$2.single, contains('mode is bad'));
    expect(saved(h), {
      'tuned': {'size': 8},
    });
    await _send(core, _set('tuned', 'size', 8));
    expect(await _show(core), 'one 8 false []');
  });

  test('a change that goes back after a /reload used it reloads again', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    core.send({..._set('tuned', 'mode', 'two'), 'apply': false});
    await _send(core, {'type': 'command', 'name': 'reload'});
    expect(await _show(core), 'two 5 false []');
    expect((await _send(core, _set('tuned', 'mode', 'one'))).$1, startsWith('Reloaded '));
    expect(await _show(core), 'one 5 false []');
  });

  test('a change during a turn is saved at once, and an older one that waits does not replace it', () async {
    final h = Harness.create();
    final hold = h.extension('hold', '''
      local free = false
      den.key("alt+f", function() free = true end)
      den.on("before_turn", function() while not free do den.sleep(1) end end)
    ''');
    final core = await h.core(extensions: [_tuned(h), hold]);
    final busy = core.messages.firstWhere((m) => m['type'] == 'prompt');
    final ended = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == 'settings');
    core.send({'type': 'prompt', 'text': 'hi'});
    await busy;
    core.send(_set('tuned', 'size', 7));
    core.send({..._set('tuned', 'size', 8), 'apply': false});
    expect(saved(h), {
      'tuned': {'size': 8},
    });
    core.send({'type': 'key', 'key': 'alt+f'});
    await ended;
    expect(saved(h), {
      'tuned': {'size': 8},
    });
    expect(await _show(core), 'one 8 false []');
  });

  test('a value in the file that does not fit gives the default', () async {
    final h = Harness.create();
    File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"tuned": {"size": "big"}}}');
    expect(await _show(await h.core(extensions: [_tuned(h)])), 'one 5 false []');
  });

  test('a new den starts on the chosen model and level; a resumed session keeps its own', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final old = await h.core();
    await prompt(old, 'hi');
    await _send(old, _set('den', 'model', 'echo/big/one'));
    await _send(old, _set('den', 'level', 'high'));

    final next = await h.core(provider: null);
    expect(next.info, allOf(containsPair('provider', 'echo'), containsPair('model', 'big/one')));
    expect(next.info, containsPair('level', 'high'));
    await old.close();
    final resumed = await h.core(provider: null, resume: old.log.sessionId);
    expect(resumed.info, allOf(containsPair('model', null), containsPair('level', 'medium')));
  });

  test('the clients get the default model and level, also after a change; none while the last one counts', () async {
    final core = await Harness.create().core();
    Matcher defaults(Object? model, Object? level) =>
        allOf(containsPair('default_model', model), containsPair('default_level', level));
    expect(core.info, defaults(null, null));

    final told = core.messages.firstWhere((m) => m['type'] == 'theme');
    await _send(core, {
      'type': 'settings',
      'set': [
        {'extension': 'den', 'key': 'model', 'value': 'echo/big'},
        {'extension': 'den', 'key': 'level', 'value': 'high'},
      ],
    });
    expect(await told, defaults('echo/big', 'high'));
    expect(core.info, defaults('echo/big', 'high'));
  });

  test('compact_at counts at once, without a reload', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'One.',
          'usage': {'input': 90000},
        },
        {'text': 'Two.'},
      ]);
    final core = await h.core();
    await prompt(core, 'one');
    expect((await _send(core, _set('den', 'compact_at', 40))).$1, 'Saved the settings.');
    expect((await prompt(core, 'two')).map((m) => m['type']), contains('compact'));
  });

  test(
    '/settings: enter opens a group and changes options; den saves each at once, and reloads when it closes',
    () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_tuned(h)]);
      await testNocterm('settings', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
        await tester.enterText('/settings');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        expect(tester.terminalState.getText(), matches(RegExp(r'› den +The options of den itself')));
        expect(tester.terminalState, isNot(containsText('Model of a new den')));

        await tester.enterText('tuned');
        await tester.sendEnter();
        expect(tester.terminalState, containsText('settings · tuned'));
        expect(tester.terminalState, isNot(containsText('Model of a new den')));
        await tester.sendEnter();
        expect(tester.terminalState, containsText('› • one'), reason: 'the list marks the value of now');
        expect(tester.terminalState, containsText('    two'));
        await tester.sendArrowDown();
        await tester.sendEnter();
        expect(tester.terminalState.getText(), matches(RegExp(r'› Mode +two')));
        expect(saved(h), {
          'tuned': {'mode': 'two'},
        }, reason: 'the menu is still open');
        expect(await _show(core), 'one 5 false []', reason: 'no reload yet');

        await tester.sendArrowDown();
        await tester.sendEnter();
        await tester.enterText('0');
        await tester.sendEnter();
        expect(tester.terminalState, containsText('a whole number from 1 to 9, please'));
        await tester.sendBackspace();
        await tester.sendBackspace();
        await tester.enterText('8');
        await tester.sendEnter();
        await tester.sendArrowDown();
        await tester.sendEnter();
        expect(tester.terminalState.getText(), matches(RegExp(r'› Loud +on')));

        await tester.sendEscape();
        expect(tester.terminalState.getText(), matches(RegExp(r'› tuned +Turns the knobs')));

        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEscape();
        await done;
        await tester.pump();
        expect(tester.terminalState, containsText('Reloaded '));
        expect(inputLine(tester), '');
      });
      expect(saved(h), {
        'tuned': {'mode': 'two', 'size': 8, 'loud': true},
      });
    },
  );

  test('/settings says what an extension does; for one without a description, how many options it has', () async {
    final h = Harness.create();
    final plain = h.extension('plain', 'den.setting("size", { type = "number", default = 5 })');
    final core = await h.core(extensions: [_tuned(h), plain]);
    await testNocterm('descriptions', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      await tester.enterText('/settings');
      await tester.sendEnter();
      expect((await listed)['descriptions'], allOf(containsPair('tuned', 'Turns the knobs'), isNot(contains('plain'))));
      await tester.pump();
      expect(tester.terminalState.getText(), matches(RegExp(r' plain +1 option\b')));
      await tester.enterText('knobs');
      expect(tester.terminalState.getText(), matches(RegExp(r'› tuned +Turns the knobs')));
    });
  });

  test('/settings lists the models as they come, on the model of now; esc goes back while they load', () async {
    final h = Harness.create();
    File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"den": {"model": "talk/b"}}}');
    final talk = h.extension('talk', '''
      local open = false
      den.command("open", function() open = true end)
      den.provider({ name = "talk", context_window = 1000, stream = function() end, models = function()
        while not open do den.sleep(1) end
        return { { id = "a" }, { id = "b" } }
      end })
    ''');
    final core = await h.core(extensions: [talk]);
    await testNocterm('model option', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      await tester.enterText('/settings');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      await tester.enterText('model of a new den');
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› • talk/b'));
      expect(tester.terminalState, containsText('loading '));
      await tester.sendEscape();
      expect(tester.terminalState, containsText('settings · den'));

      await tester.sendEnter();
      final all = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
      core.send({'type': 'command', 'name': 'open'});
      await all;
      await tester.pump();
      expect(tester.terminalState, containsText('› • talk/b'));
      expect(tester.terminalState, containsText('talk/a'));
      expect(tester.terminalState, isNot(containsText('loading ')));
    });
  });

  group('an option that the extension declares while it loads', () {
    test('is in /settings, and the extension gets its saved value', () async {
      final h = Harness.create();
      final dir = h.extension('late', '''
        local size = den.setting("size", { type = "number", label = "Size", default = 5, max = 9 })
        den.command("show", function() return size .. " " .. den.setting("size") end)
        den.command("more", function() den.setting("other", { type = "text", default = "" }) end)
      ''');
      final core = await h.core(extensions: [dir]);
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      core.send({'type': 'settings'});
      final option = ((await listed)['settings'] as List).cast<Map>().singleWhere((s) => s['extension'] == 'late');
      expect(option, allOf(containsPair('label', 'Size'), containsPair('value', 5)));

      expect((await _send(core, _set('late', 'size', 10))).$2.single, contains('"10" does not fit Size'));
      await _send(core, _set('late', 'size', 7));
      expect(await _show(core), '7 7');
      expect(
        (await _send(core, {'type': 'command', 'name': 'more'})).$2.single,
        contains('declare "other" while the extension loads'),
      );
    });

    test('must be new and right', () async {
      final h = Harness.create();
      final dir = h.extension('late', '''
        local function try(key, declaration) return select(2, pcall(den.setting, key, declaration)) end
        local text = { type = "text", default = "" }
        den.setting("twice", text)
        local errors = { try("twice", text), try("odd", { type = "odd" }), try("label", { type = "secret", label = 1 }) }
        den.command("show", function() return table.concat(errors, "|") end)
      ''');
      expect(
        await _show(await h.core(extensions: [dir])),
        allOf(
          contains('"twice" is there already'),
          contains('unknown type: odd'),
          contains('"label" has the wrong type'),
        ),
      );
    });
  });

  group('options with names', () {
    Future<Map<Object?, Object?>> option(Core core, String key) async {
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      core.send({'type': 'settings'});
      return ((await listed)['settings'] as List).cast<Map>().singleWhere(
        (s) => s['extension'] == 'named' && s['key'] == key,
      );
    }

    test('a list and numbers reach the extension as tables; the file has an array and an object', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_named(h)]);
      expect(await _show(core), 'red / one=5');

      expect((await _send(core, _set('named', 'colors', ['blue', 'gone']))).$2, isEmpty);
      expect((await _send(core, _set('named', 'times', {'two': 7, 'one': 1}))).$2, isEmpty);
      expect(await _show(core), 'blue,gone / one=1,two=7');
      expect(saved(h), {
        'named': {
          'colors': ['blue', 'gone'],
          'times': {'two': 7, 'one': 1},
        },
      });

      expect((await _send(core, _set('named', 'colors', <String>[]))).$2, isEmpty);
      expect((await _send(core, _set('named', 'times', <String, int>{}))).$2, isEmpty);
      expect(await _show(core), ' / ', reason: 'empty is a value of its own, not the default');

      await _send(core, _set('named', 'colors', ['red']));
      await _send(core, _set('named', 'times', {'one': 5}));
      expect(saved(h), isNull, reason: 'a default is not kept');
    });

    test('refuse a value that does not fit', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [_named(h)]);
      for (final (key, value) in [
        ('colors', 'red, blue'),
        ('colors', [1]),
        ('colors', ['']),
        ('times', {'one': 10}),
        ('times', {'one': 'x'}),
        ('times', {'': 1}),
      ]) {
        expect((await _send(core, _set('named', key, value))).$2.single, contains('does not fit'), reason: '$value');
      }
    });

    test('read the text with commas of an older den', () async {
      final h = Harness.create();
      File(
        '${h.dataDir}/settings.json',
      ).writeAsStringSync('{"options": {"named": {"colors": "blue, gone", "times": "two=7, wrong, a/b = 3, one=99"}}}');
      expect(await _show(await h.core(extensions: [_named(h)])), 'blue,gone / a/b=3,two=7');
    });

    test('read other separators of an older den, and leave out only the entries that are wrong', () async {
      final h = Harness.create();
      final file = File('${h.dataDir}/settings.json');
      file.writeAsStringSync('{"options": {"named": {"colors": "blue; gone"}}}');
      expect(await _show(await h.core(extensions: [_named(h)])), 'blue,gone / one=5');
      file.writeAsStringSync(
        '{"options": {"named": {"colors": ["blue", "", 1], "times": {"two": 7, "one": "5", "big": 10}}}}',
      );
      expect(await _show(await h.core(extensions: [_named(h)])), 'blue / two=7');
    });

    test('take their names from the extension, or from den', () async {
      final h = Harness.create();
      final core = await h.core(
        extensions: [_named(h, init: 'den.setting("times", { choices = { "found", "one", "found" } })')],
      );
      expect((await option(core, 'colors'))['choices'], ['red', 'blue']);
      expect((await option(core, 'times'))['choices'], ['found', 'one']);
      expect(
        (await option(core, 'others'))['choices'],
        allOf(contains('bash'), isNot(contains('named')), isNot(contains('echo'))),
      );
      expect((await option(core, 'hosts'))['choices'], containsAll(['claude-code', 'echo']));
    });

    /// Opens `/settings` with [_named] and the saved [options], and runs [body] in the group of the extension. Then it
    /// saves, and returns what the file has.
    late Core core;
    Future<Object?> inGroup(
      Map<String, Object?> options,
      Future<void> Function(NoctermTester tester) body, {
      String init = '',
    }) async {
      final h = Harness.create();
      final file = File('${h.dataDir}/settings.json')
        ..writeAsStringSync(
          jsonEncode({
            'options': {'named': options},
          }),
        );
      core = await h.core(extensions: [_named(h, init: init)]);
      await testNocterm('names', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
        await tester.enterText('/settings');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        await tester.enterText('named');
        await tester.sendEnter();
        await body(tester);
        await tester.sendEscape();
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEscape();
        await done;
      });
      return ((jsonDecode(file.readAsStringSync()) as Map)['options'] as Map?)?['named'];
    }

    test('numbers of providers have one name for all models: the one with a / at the end wins', () async {
      final h = Harness.create();
      File('${h.dataDir}/settings.json').writeAsStringSync(
        '{"options": {"named": {"hosts": {"away/": 10, "away": 25, "away/a/": 3, "echo/": 2}, "times": {"one/": 1}}}}',
      );
      final core = await h.core(extensions: [_named(h)]);
      expect((await option(core, 'hosts'))['value'], {'away': 10, 'away/a/': 3, 'echo': 2});
      expect((await option(core, 'times'))['value'], {'one/': 1}, reason: 'these are no providers');
    });

    Future<void> delete(NoctermTester tester) => tester.sendKeyEvent(ctrl(LogicalKey.keyD));

    test('a list is a checklist: enter turns a name on or off, and only a name that is missing can go', () async {
      final left = await inGroup(
        {
          'colors': ['red', 'gone', 'old'],
        },
        (tester) async {
          String screen() => tester.terminalState.getText();
          expect(screen(), matches(RegExp(r'› Colors +1 on, 3 off')));
          await tester.sendEnter();
          expect(screen(), allOf(contains('› [x] blue'), contains('  [ ] red')));
          expect(screen(), matches(RegExp(r'\[ \] gone +not available now')));

          await delete(tester);
          expect(screen(), contains('cannot remove blue, because it is available'));
          await tester.sendEnter();
          expect(screen(), contains('› [ ] blue'));
          await tester.enterText('old');
          await tester.sendEnter();
          expect(screen(), contains('enter again removes old'));
          await tester.sendEnter();
          expect(screen(), isNot(contains('[ ] old')));
          for (var i = 0; i < 'old'.length; i++) {
            await tester.sendBackspace();
          }
          expect(screen(), contains('[ ] blue'), reason: 'the change stays');
          await tester.sendEscape();
          expect(screen(), matches(RegExp(r'› Colors +0 on, 3 off')));
        },
      );
      expect(left, {
        'colors': ['red', 'gone', 'blue'],
      });
    });

    test('numbers have a row for each provider: enter changes one, and ctrl+d removes it', () async {
      final left = await inGroup(
        {
          'hosts': {'echo/big': 2, 'gone': 3, 'away': 4},
        },
        (tester) async {
          String screen() => tester.terminalState.getText();
          await tester.enterText('hosts');
          expect(screen(), matches(RegExp(r'› Hosts +echo/big 2, gone 3 *\n')), reason: 'nobody typed the default');
          await tester.sendEnter();
          expect(screen(), matches(RegExp(r'› claude-code +not set')));
          expect(screen(), matches(RegExp(r'echo/big +2 *\n')), reason: 'its provider is there');
          expect(screen(), matches(RegExp(r'gone +3 · provider not loaded')));
          expect(screen(), isNot(contains('away')));

          await tester.sendEnter();
          await tester.sendEnter();
          expect(screen(), contains('a whole number, please'), reason: 'an empty line removes nothing');
          await tester.enterText('50');
          await tester.sendEnter();
          expect(screen(), matches(RegExp(r'› claude-code +50')));
          await delete(tester);
          expect(screen(), contains('ctrl+d again removes the number of claude-code'));
          await delete(tester);
          expect(screen(), matches(RegExp(r'› claude-code +not set')));
          await delete(tester);
          expect(screen(), contains('claude-code has no number. Its row stays'));

          await tester.enterText('gone');
          expect(screen(), isNot(contains('has no number')), reason: 'the next key counts as always');
          await delete(tester);
          await tester.sendEscape();
          expect(screen(), contains('gone '), reason: 'it only cancels');
          await delete(tester);
          await delete(tester);
          expect(screen(), contains('no match'));
          await tester.sendEscape();
        },
      );
      expect(left, {
        'hosts': {'echo/big': 2, 'away': 4},
      });
    });

    test('numbers of providers take a model, or a group of them, from the list of all models', () async {
      const router = '''
        den.provider({ name = "router", context_window = 1000, stream = function() end, models = function()
          return { { id = "cx/gpt-6" }, { id = "cx/gpt-6-review" }, { id = "kr/glm" }, { id = "plain" } }
        end })
      ''';
      final left = await inGroup({}, init: router, (tester) async {
        String screen() => tester.terminalState.getText();
        Future<void> openModels() async {
          await tester.enterText('add models');
          final all = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
          await tester.sendEnter();
          await all;
          await tester.pump();
        }

        await tester.enterText('hosts');
        await tester.sendEnter();
        await openModels();
        await tester.enterText('router');
        expect(screen(), matches(RegExp(r'› router/cx/ +all 2 models')));
        expect(screen(), matches(RegExp(r'  router/kr/ +its 1 model')));
        expect(screen(), isNot(contains('router/plain/')));
        await tester.sendEnter();
        await tester.enterText('25');
        await tester.sendEnter();
        expect(screen(), matches(RegExp(r'› router/cx/ +25')));

        await openModels();
        await tester.enterText('review');
        expect(screen(), contains('› router/cx/gpt-6-review'));
        await tester.sendEnter();
        await tester.enterText('0');
        await tester.sendEnter();
        expect(screen(), matches(RegExp(r'› router/cx/gpt-6-review +0')));
        await tester.sendEscape();
      });
      expect(left, {
        'hosts': {'away': 4, 'router/cx/': 25, 'router/cx/gpt-6-review': 0},
      });
    });

    test('numbers that are not for providers can have any name', () async {
      final left = await inGroup({}, (tester) async {
        await tester.enterText('times');
        await tester.sendEnter();
        await tester.enterText('add a name');
        await tester.sendEnter();
        await tester.sendEnter();
        expect(tester.terminalState, containsText('a name, please'));
        await tester.enterText('two ');
        await tester.sendEnter();
        await tester.enterText('7');
        await tester.sendEnter();
        expect(tester.terminalState.getText(), matches(RegExp(r'› two +7')));
        await tester.sendEscape();
      });
      expect(left, {
        'times': {'one': 5, 'two': 7},
      });
    });

    test('a wrong declaration says what is wrong', () async {
      final h = Harness.create();
      final dir = _named(
        h,
        init: '''
        local function try(key, declaration) return select(2, pcall(den.setting, key, declaration)) end
        local errors = {
          try("nope", { choices = { "a" } }),
          try("colors", { choices = { 1 } }),
          try("a", { type = "list", default = "x, y" }),
          try("b", { type = "list", default = {}, from = "files" }),
          try("c", { type = "text", default = "", from = "providers" }),
          try("plain", { choices = { "a" } }),
        }
        den.command("errors", function() return table.concat(errors, "|") end)
      ''',
      );
      final (text, _) = await _send(await h.core(extensions: [dir]), {'type': 'command', 'name': 'errors'});
      expect(
        text,
        allOf([
          contains('no setting "nope"'),
          contains('a field of "colors" has the wrong type'),
          contains('"a" has a wrong default'),
          contains('"b" has an unknown from: files'),
          contains('"c" cannot have from'),
          contains('"plain" is there already'),
        ]),
      );
    });
  });

  group('secrets', () {
    const secret = 'plain-value-123';
    String keyed(Harness h) {
      final dir = h.extension('keyed', '''
        den.command("key", function() return "[" .. den.setting("key") .. "]" end)
        den.command("all", function() return den.json.encode(den.secrets()) end)
      ''');
      File('$dir/extension.json').writeAsStringSync(
        jsonEncode({
          'name': 'keyed',
          'settings': {
            'key': {'type': 'secret', 'label': 'API key'},
          },
        }),
      );
      return dir;
    }

    File auth(Harness h) => File('${h.dataDir}/auth.json');

    test('a secret goes to auth.json, which only the user can read; its extension gets it', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [keyed(h)]);
      final seen = <String>[];
      core.messages.listen((m) => seen.add(jsonEncode(m)));

      await _send(core, _set('keyed', 'key', secret));
      expect(jsonDecode(auth(h).readAsStringSync()), {
        'keyed': {'key': secret},
      });
      if (!Platform.isWindows) expect(auth(h).statSync().modeString(), 'rw-------');
      expect(File('${h.dataDir}/settings.json').readAsStringSync(), isNot(contains(secret)));

      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      core.send({'type': 'settings'});
      final option = ((await listed)['settings'] as List).cast<Map>().singleWhere((s) => s['extension'] == 'keyed');
      expect(option['value'], isTrue);
      expect(seen.join(), isNot(contains(secret)));
      expect(h.logFile.readAsStringSync(), isNot(contains(secret)));

      expect((await _send(core, {'type': 'command', 'name': 'key'})).$1, '[$secret]');
      expect((await _send(core, {'type': 'command', 'name': 'all'})).$2.single, contains('"secrets" capability'));

      await _send(core, _set('keyed', 'key', ''));
      expect(jsonDecode(auth(h).readAsStringSync()), isEmpty);
    });

    test('a command has it in no variable', () async {
      final h = Harness.create();
      auth(h).writeAsStringSync(
        jsonEncode({
          'keyed': {'key': secret},
        }),
      );
      h.script([
        {
          'tool_calls': [
            {
              'id': 'b1',
              'name': 'bash',
              'input': {'command': 'env | grep -c $secret'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
      await prompt(await h.core(extensions: [keyed(h)]), 'go');
      final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
      expect(result['content'], startsWith('0\n'));
    });

    test('a broken auth.json stops the start without a word of its content', () async {
      final h = Harness.create();
      auth(h).writeAsStringSync('{"web": {"key": "$secret"');
      final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);
      expect(code, 1);
      expect(err, allOf(contains('auth.json is not valid'), isNot(contains(secret))));
    });

    test('/settings hides the line and shows only whether it is set', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [keyed(h)]);
      await testNocterm('secret', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
        await tester.enterText('/settings');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        // Typing finds an option without its group.
        await tester.enterText('api keyed');
        expect(tester.terminalState, containsText('not set'));
        await tester.sendEnter();
        await tester.enterText(secret);
        expect(tester.terminalState, isNot(containsText('plain')));
        await tester.sendEnter();
        expect(tester.terminalState.getText(), matches(RegExp(r'› API key +set')));
        expect(tester.terminalState, isNot(containsText('plain')));

        await tester.sendEnter();
        expect(tester.terminalState, containsText('empty keeps the old one'));
        await tester.sendEnter();
        expect(tester.terminalState.getText(), matches(RegExp(r'› API key +set')));
        expect(auth(h).readAsStringSync(), contains(secret), reason: 'den saved it, and an empty line removes nothing');
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEscape();
        await tester.sendEscape();
        await done;
      });
      expect(auth(h).readAsStringSync(), contains(secret));
    });

    test('in /settings, ctrl+d twice removes a secret', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [keyed(h)]);
      final set = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send(_set('keyed', 'key', secret));
      await set;
      await testNocterm('remove secret', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
        await tester.enterText('/settings');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        await tester.enterText('api keyed');
        await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
        expect(tester.terminalState, containsText('ctrl+d again removes API key'));
        expect(auth(h).readAsStringSync(), contains(secret));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
        expect(tester.terminalState.getText(), matches(RegExp(r'› API key +not set')));
        await tester.sendKeyEvent(ctrl(LogicalKey.keyD));
        expect(tester.terminalState, containsText('nothing to remove: API key is not set'));
      });
      expect(auth(h).readAsStringSync(), isNot(contains(secret)));
    });
  });
}
