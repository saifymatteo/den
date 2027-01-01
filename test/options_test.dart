import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';
import 'tui_test.dart' show inputLine, pumpTui;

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

  test('/settings: enter opens a group and changes options; esc goes back, then saves all at once', () async {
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
  });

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
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEscape();
        await tester.sendEscape();
        await done;
      });
      expect(auth(h).readAsStringSync(), contains(secret));
    });
  });
}
