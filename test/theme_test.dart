import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/core/colors.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart' show Color;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  /// Writes the theme file [name] of the user.
  void write(Harness h, String name, Object? json) => File('${h.dataDir}/themes/$name.json')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(json is String ? json : jsonEncode(json));

  Future<void> pump(NoctermTester tester, Harness h, Core core) => tester.pumpComponent(
    DenTui(messages: core.messages, send: core.send, info: core.info, themes: Themes.open(h.dataDir)),
  );

  /// The color of the first sign of [text].
  Color? colorOf(NoctermTester tester, String text) {
    final at = tester.terminalState.findText(text).first;
    return tester.terminalState.getCellAt(at.x, at.y)!.style.color;
  }

  /// Types [text], closes the popup of the commands, and presses Enter.
  Future<void> run(NoctermTester tester, String text) async {
    await tester.enterText(text);
    await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.escape));
    await tester.sendEnter();
  }

  const down = KeyboardEvent(logicalKey: LogicalKey.arrowDown);
  const escape = KeyboardEvent(logicalKey: LogicalKey.escape);

  test('/theme shows the marked theme at once; Esc goes back, Enter saves it for the next den', () async {
    final h = Harness.create()
      ..script([
        {'text': '# Plan'},
      ]);
    final core = await h.core();
    await testNocterm('theme', (tester) async {
      await pump(tester, h, core);
      final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      await tester.enterText('go');
      await tester.sendEnter();
      await done;
      await tester.pump();
      expect(colorOf(tester, 'Plan'), builtInThemes['den']!.accent);

      await run(tester, '/theme');
      expect(tester.terminalState, containsText('› • den'));
      await tester.sendKeyEvent(down);
      // Also the reply, which was drawn before.
      expect(colorOf(tester, 'Plan'), builtInThemes['catppuccin-latte']!.accent);
      await tester.sendKeyEvent(escape);
      expect(colorOf(tester, 'Plan'), builtInThemes['den']!.accent);

      await run(tester, '/theme');
      await tester.enterText('dracula');
      expect(colorOf(tester, 'Plan'), builtInThemes['dracula']!.accent);
      final saved = core.messages.firstWhere((m) => m['type'] == 'command_end');
      await tester.sendEnter();
      await saved;
      await tester.pump();
      expect(colorOf(tester, 'Plan'), builtInThemes['dracula']!.accent);
    });
    expect((await h.core()).info['theme'], 'dracula');
  });

  test('a menu that opens over /theme ends its preview', () async {
    final core = await Harness.create().core();
    final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
    await testNocterm('late sessions', (tester) async {
      await tester.pumpComponent(DenTui(messages: messages.stream, send: (_) {}, info: core.info));
      messages.add({'type': 'text_delta', 'text': '# Plan'});
      await run(tester, '/resume');
      await run(tester, '/theme');
      await tester.sendKeyEvent(down);
      expect(colorOf(tester, 'Plan'), builtInThemes['catppuccin-latte']!.accent);
      messages.add({
        'type': 'sessions',
        'sessions': [
          {'id': 's1', 'label': 'old work'},
        ],
      });
      await tester.pump();
      expect(tester.terminalState, containsText('resume a session'));
      expect(colorOf(tester, 'Plan'), builtInThemes['den']!.accent);
    });
  });

  test('/theme <name> sets a theme; an unknown name is an error', () async {
    final h = Harness.create();
    final core = await h.core();
    await testNocterm('name', (tester) async {
      await pump(tester, h, core);
      await run(tester, '/theme nope');
      expect(tester.terminalState, containsText('/theme does not accept "nope"; it accepts: den,'));
      final told = core.messages.firstWhere((m) => m['type'] == 'theme');
      await run(tester, '/theme nord');
      expect((await told)['theme'], 'nord');
      // A file that the user adds while den runs.
      write(h, 'mine', {'base': 'nord'});
      final own = core.messages.firstWhere((m) => m['type'] == 'theme');
      await run(tester, '/theme mine');
      expect(tester.terminalState, isNot(containsText('does not accept "mine"')));
      expect((await own)['theme'], 'mine');
    });
  });

  test('a theme file changes the colors of its base; a wrong file is a warning', () async {
    final h = Harness.create();
    write(h, 'mine', {'base': 'nord', 'accent': '#010203'});
    write(h, 'typo', {'acent': '#010203'});
    write(h, 'word', {'accent': 'red'});
    write(h, 'base', {'base': 'nope'});
    write(h, 'broken', '{');
    final themes = Themes.open(h.dataDir);
    expect(themes.names.first, 'mine');
    expect(themes['mine']!.accent, const Color(0x010203));
    expect(themes['mine']!.good, builtInThemes['nord']!.good);
    expect(themes.problems, [
      contains('themes/base.json: base must be one of den, '),
      startsWith('themes/broken.json: '),
      'themes/typo.json: no color is named acent',
      'themes/word.json: accent must be a #rrggbb color',
    ]);
    final core = await h.core();
    await testNocterm('warnings', (tester) async {
      await pump(tester, h, core);
      expect(tester.terminalState, containsText('warning: themes/typo.json: no color is named acent'));
    });
  });

  test('a themes directory that den cannot read is a warning', () {
    final h = Harness.create();
    write(h, 'mine', {'base': 'nord'});
    final dir = '${h.dataDir}/themes';
    Process.runSync('chmod', ['000', dir]);
    addTearDown(() => Process.runSync('chmod', ['700', dir]));
    final themes = Themes.open(h.dataDir);
    expect(themes.problems.single, startsWith('themes: '));
    expect(themes['nord'], isNotNull);
  }, skip: Platform.isWindows ? 'no chmod' : null);

  test('a chosen theme that is gone gives the default one and a warning', () async {
    final h = Harness.create();
    File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"den": {"theme": "gone"}}}');
    final core = await h.core();
    await testNocterm('gone', (tester) async {
      await pump(tester, h, core);
      expect(tester.terminalState, containsText('no theme is named gone'));
    });
  });

  test('a color name of an extension follows the theme; #rrggbb stays', () async {
    final h = Harness.create();
    final ext = h.extension('named', '''
      den.on("session_start", function()
        den.ui.status("a", "named", { color = "good" })
        den.ui.status("b", "fixed", { color = "#010203" })
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    await testNocterm('names', (tester) async {
      final messages = StreamController<Map<String, Object?>>.broadcast(sync: true);
      await tester.pumpComponent(DenTui(messages: messages.stream, send: core.send, info: core.info));
      for (final theme in builtInThemes.keys) {
        messages.add({'type': 'theme', 'theme': theme});
        await tester.pump();
        expect(colorOf(tester, 'named'), builtInThemes[theme]!.good);
        expect(colorOf(tester, 'fixed'), const Color(0x010203));
      }
    });
    for (final name in colorNames) {
      expect(palette.colorOf(name), isNotNull, reason: name);
    }
  });

  test('the text on each band and on a button is readable in each theme', () {
    const contrast = Palette.contrast;
    expect(contrast(const Color(0x000000), const Color(0xffffff)), closeTo(21, 0.01));

    for (final MapEntry(key: name, value: p) in builtInThemes.entries) {
      for (final band in [p.promptBackground, p.extensionBackground, p.toolBackground]) {
        expect(contrast(p.bandText, band), greaterThan(4.5), reason: name);
      }
      for (final band in [p.extensionBackground, p.toolBackground]) {
        final on = p.on(band);
        for (final color in [on.accent, on.good, on.warning, on.bad, on.info, on.link, on.code, on.dim]) {
          expect(contrast(color, band), greaterThanOrEqualTo(4.5), reason: '$name $color on $band');
        }
      }
      expect(contrast(p.extension, p.extensionBackground), greaterThan(2.7), reason: '$name extension');
      expect(contrast(p.dim, p.toolBackground), greaterThan(3), reason: '$name tool');
      expect(contrast(p.onAccent, p.accent), greaterThan(3), reason: '$name button');
    }
  });
}

final palette = builtInThemes[defaultTheme]!;
