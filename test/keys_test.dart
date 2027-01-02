import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/keymap.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show ctrl, inputLine;

KeyboardEvent alt(LogicalKey key) => KeyboardEvent(logicalKey: key, modifiers: const ModifierKeys(alt: true));

void main() {
  File file(Harness h) => File('${h.dataDir}/keybindings.json');
  Object? saved(Harness h) => jsonDecode(file(h).readAsStringSync());

  /// Shows the TUI of [core] with the key bindings [json] in the data dir.
  Future<void> pump(NoctermTester tester, Harness h, Core core, [Map<String, Object?>? json]) {
    if (json != null) file(h).writeAsStringSync(jsonEncode(json));
    return tester.pumpComponent(
      DenTui(messages: core.messages, send: core.send, info: core.info, keymap: Keymap.open(h.dataDir)),
    );
  }

  test('a key of the file runs an action of pi or a command, and the draft in the input stays', () async {
    final h = Harness.create();
    final ext = h.extension('hello', 'den.command("hello", function() return "hi there" end)');
    final core = await h.core(extensions: [ext]);
    await testNocterm('run', (tester) async {
      await pump(tester, h, core, {
        r'$schema': 'https://pi.dev/schemas/keybindings.schema.json',
        'app.session.new': 'alt+n',
        '/hello': ['Shift+Ctrl+Alt+H', 'alt+h'],
      });
      expect(tester.terminalState, isNot(containsText('warning')));
      await tester.enterText('my draft');

      var done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.sendKeyEvent(alt(LogicalKey.keyH));
      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('hi there'));

      final before = core.log.sessionId;
      done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.sendKeyEvent(alt(LogicalKey.keyN));
      await done;
      expect(core.log.sessionId, isNot(before));
      expect(inputLine(tester), 'my draft');
    });
  });

  test('a changed key replaces the default, whose key then does nothing', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core();
    await testNocterm('replace', (tester) async {
      await pump(tester, h, core, {'app.tools.expand': 'alt+o', 'tui.editor.deleteWordBackward': <String>[]});
      final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      await tester.enterText('go');
      await tester.sendEnter();
      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('Read 1 file'));
      await tester.enterText('one two');
      await tester.sendKeyEvent(ctrl(LogicalKey.keyO));
      await tester.sendKeyEvent(ctrl(LogicalKey.keyW));
      await tester.sendKeyEvent(
        const KeyboardEvent(logicalKey: LogicalKey.keyQ, character: 'q', modifiers: ModifierKeys(alt: true)),
      );
      expect(inputLine(tester), 'one two', reason: 'nothing typed, nothing deleted');
      expect(tester.terminalState, isNot(containsText('alpha')));
      await tester.sendKeyEvent(alt(LogicalKey.keyO));
      expect(tester.terminalState, containsText('alpha'));
    });
  });

  test('a key of an extension can move; the extension still gets its own', () async {
    final h = Harness.create();
    final ext = h.extension('keyed', '''
      den.key("alt+g", function() den.ui.insert("pressed") end, { action = "app.go", description = "Go" })
    ''');
    final core = await h.core(extensions: [ext]);
    await testNocterm('extension', (tester) async {
      await pump(tester, h, core, {'app.go': 'f5'});
      await tester.sendKeyEvent(alt(LogicalKey.keyG));
      expect(inputLine(tester), '');
      final inserted = core.messages.firstWhere((m) => m['type'] == 'insert');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.f5));
      await inserted;
      await tester.pump();
      expect(inputLine(tester), 'pressed');
    });
  });

  test('an image that a key inserts needs a text that stands for it, and a path', () async {
    final h = Harness.create();
    final ext = h.extension('keyed', '''
      den.key("alt+g", function() den.ui.insert(" ", { image = "a.png" }) end)
      den.key("alt+h", function() den.ui.insert("[a]", { image = 1 }) end)
    ''');
    final core = await h.core(extensions: [ext]);
    for (final (key, problem) in [
      ('alt+g', 'an image needs a text that stands for it'),
      ('alt+h', 'image must be a path'),
    ]) {
      final error = core.messages.firstWhere((m) => m['type'] == 'error');
      core.send({'type': 'key', 'key': key});
      expect((await error)['message'], contains('den.ui.insert: $problem'));
    }
  });

  test('wrong entries give a warning and leave the default; a broken file leaves all of them', () async {
    final h = Harness.create();
    final core = await h.core();
    await testNocterm('wrong', (tester) async {
      await pump(tester, h, core, {
        'app.tools.expand': 'x',
        'app.exit': 'ctrl+c',
        'app.interrupt': 'hyper+k',
        'app.editor.external': 'alt+t',
      });
      expect(tester.terminalState, containsText('"app.tools.expand": "x" needs ctrl or alt'));
      expect(tester.terminalState, containsText('"app.exit": "ctrl+c" stays with den'));
      expect(tester.terminalState, containsText('"app.interrupt": "hyper+k" is no key'));
      expect(tester.terminalState, containsText('den has no action app.editor.external'));
    });
    expect(Keymap.open(h.dataDir).keysOf('app.tools.expand'), ['ctrl+o']);
    file(h).writeAsStringSync('{');
    final keymap = Keymap.open(h.dataDir);
    expect(keymap.problems.single, contains('not valid JSON'));
    expect(keymap.keysOf('app.interrupt'), ['escape']);
  });

  test('/keys sets a key by pressing it, takes it from another action, and keeps what den does not know', () async {
    final h = Harness.create();
    final core = await h.core();
    await testNocterm('screen', (tester) async {
      await pump(tester, h, core, {'app.session.rename': 'alt+y', 'app.session.resume': 'alt+n'});
      final listed = core.messages.firstWhere((m) => m['type'] == 'commands');
      await tester.enterText('/keys ');
      await tester.sendEnter();
      await listed;
      await tester.pump();
      await tester.enterText('start new session');
      await tester.sendEnter();
      expect(tester.terminalState, containsText('Start a new session: press the new key'));
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyN, character: 'n'));
      expect(tester.terminalState, containsText('n needs ctrl or alt'));
      await tester.sendKeyEvent(alt(LogicalKey.keyN));
      expect(tester.terminalState.getText(), matches(RegExp(r'› Start a new session +alt\+n · app\.session\.new')));
      expect(saved(h), {'app.session.rename': 'alt+y', 'app.session.resume': <Object?>[], 'app.session.new': 'alt+n'});

      await tester.sendEnter();
      await tester.sendKey(LogicalKey.delete);
      expect(saved(h), {'app.session.rename': 'alt+y', 'app.session.resume': <Object?>[]});
      await tester.sendEscape();
      expect(inputLine(tester), '');
    });
  });

  test('/reload reads the file again', () async {
    final h = Harness.create();
    final core = await h.core();
    await testNocterm('reload', (tester) async {
      await pump(tester, h, core);
      file(h).writeAsStringSync('{"app.exit": "x"}');
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'reload'});
      await done;
      await tester.pump();
      expect(tester.terminalState, containsText('"app.exit": "x" needs ctrl or alt'));
    });
  });
}
