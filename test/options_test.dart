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

  test('/settings: enter flips, opens a list or a line; esc saves all at once', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [_tuned(h)]);
    await testNocterm('settings', (tester) async {
      await pumpTui(tester, core);
      final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
      await tester.enterText('/settings');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      expect(tester.terminalState.getText(), matches(RegExp(r'› den · Model +last · Model of a new den')));

      await tester.enterText('tuned');
      await tester.sendEnter();
      expect(tester.terminalState, containsText('› one'), reason: 'the list marks the value of now');
      await tester.sendArrowDown();
      await tester.sendEnter();
      expect(tester.terminalState.getText(), matches(RegExp(r'› tuned · Mode +two')));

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
      expect(tester.terminalState.getText(), matches(RegExp(r'› tuned · Loud +on')));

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
}
