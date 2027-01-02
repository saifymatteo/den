import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show inputLine, pumpTui;

void main() {
  group('the popup of arguments', () {
    const servers = '''
      local state = { docs = "on", time = "off" }
      local server = { name = "server", description = "A server", required = true, choices = function()
        return { { value = "docs", description = state.docs }, { value = "time", description = state.time },
          { value = "my time", description = "on" } }
      end }
      den.command("srv", function() return "the list" end, { description = "Servers", subcommands = {
        { name = "on", description = "Turn it on", argument = server,
          run = function(name) state[name] = "now on" return "turned on " .. name end },
        { name = "off", description = "Turn it off", argument = server, run = function(name) return "off " .. name end },
        { name = "refresh", description = "Read one again", run = function() return "one" end,
          argument = { name = "what", description = "What to read" } },
        { name = "refresh all", description = "Read all again", run = function() return "everything" end },
      } })
      den.command("say", function(text) return "said " .. text end, { description = "Say it",
        argument = { name = "text", description = "What to say", required = true } })
      den.command("broken", function() end, { argument = { name = "x", description = "X",
        choices = function() error("no list today", 0) end } })
    ''';

    /// Types [text]. With [until], waits for that message of the core.
    Future<void> type(NoctermTester tester, Core core, String text, {String? until}) async {
      final answer = until == null ? null : core.messages.firstWhere((m) => m['type'] == until);
      await tester.enterText(text);
      await answer;
      await tester.pump();
    }

    Future<void> key(NoctermTester tester, Core core, LogicalKey key, {String? until}) async {
      final answer = until == null ? null : core.messages.firstWhere((m) => m['type'] == until);
      await tester.sendKeyEvent(KeyboardEvent(logicalKey: key));
      await answer;
      await tester.pump();
    }

    /// The rows of the popup, without the spaces that align them.
    List<String> rows(NoctermTester tester) {
      final lines = tester.terminalState.getText().split('\n');
      final rule = lines.lastIndexWhere((l) => l.startsWith('─'));
      return [
        for (final line in lines.skip(rule + 1))
          if (RegExp(r'^ [→ ] \S').hasMatch(line)) line.trim().replaceAll(RegExp(' {2,}'), '  '),
      ];
    }

    Future<void> testPopup(Future<void> Function(NoctermTester tester, Core core) body) async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('srv', servers)]);
      await testNocterm('arguments', size: const Size(100, 30), (tester) async {
        await pumpTui(tester, core);
        await body(tester, core);
      });
    }

    test('a space after the name shows the subcommands, then the values of now', () async {
      await testPopup((tester, core) async {
        await type(tester, core, '/srv', until: 'commands');
        await type(tester, core, ' ');
        expect(rows(tester), [
          'on <server>  Turn it on',
          'off <server>  Turn it off',
          'refresh [what]  Read one again',
          'refresh all  Read all again',
        ]);
        await type(tester, core, 'of');
        expect(rows(tester), ['→ off <server>  Turn it off']);

        await type(tester, core, 'f ', until: 'choices');
        expect(rows(tester), ['→ docs  on', 'time  off', 'my time  on']);
        await type(tester, core, 'ti');
        expect(rows(tester), ['→ time  off', 'my time  on'], reason: 'the start of a value first');
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'off time');
        await tester.pump();
        expect(inputLine(tester), '');
      });
    });

    test('Tab completes each part and shows the next one', () async {
      await testPopup((tester, core) async {
        await type(tester, core, '/sr', until: 'commands');
        await key(tester, core, LogicalKey.tab);
        expect(inputLine(tester), '/srv');
        expect(rows(tester).first, 'on <server>  Turn it on');
        await key(tester, core, LogicalKey.tab, until: 'choices');
        expect(inputLine(tester), '/srv on');
        expect(rows(tester), ['→ docs  on', 'time  off', 'my time  on']);
        await key(tester, core, LogicalKey.arrowDown);
        await key(tester, core, LogicalKey.arrowDown);
        await key(tester, core, LogicalKey.tab);
        expect(inputLine(tester), '/srv on my time');
        expect(rows(tester), isEmpty);

        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'turned on my time');
      });
    });

    test('Enter runs what can run as it stands, and completes what still needs a value', () async {
      await testPopup((tester, core) async {
        // Nothing is marked, so this is /srv alone.
        await type(tester, core, '/srv ', until: 'commands');
        var end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'the list');

        await type(tester, core, '/srv on', until: 'commands');
        await key(tester, core, LogicalKey.enter, until: 'choices');
        expect(inputLine(tester), '/srv on');
        expect(rows(tester).first, '→ docs  on');
        await key(tester, core, LogicalKey.escape);
        expect(rows(tester), isEmpty);
        await tester.sendKeyEvent(
          const KeyboardEvent(logicalKey: LogicalKey.keyC, modifiers: ModifierKeys(ctrl: true)),
        );

        await type(tester, core, '/srv refresh', until: 'commands');
        expect(rows(tester), ['→ refresh [what]  Read one again', 'refresh all  Read all again']);
        await key(tester, core, LogicalKey.arrowDown);
        end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'everything');
      });
    });

    test('free text shows what to type, and then leaves the keys alone', () async {
      await testPopup((tester, core) async {
        await type(tester, core, '/say', until: 'commands');
        await key(tester, core, LogicalKey.enter);
        expect(inputLine(tester), '/say', reason: 'it cannot run without its text');
        expect(rows(tester), ['<text>  What to say']);
        await type(tester, core, 'on');
        expect(rows(tester), isEmpty);
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'said on');
      });
    });

    test('a newline after the name ends it too, for a command of an extension and one of den', () async {
      await testPopup((tester, core) async {
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await type(tester, core, '/say');
        // As from the key for a new line.
        await tester.sendKeyEvent(
          const KeyboardEvent(logicalKey: LogicalKey.keyJ, modifiers: ModifierKeys(ctrl: true)),
        );
        await type(tester, core, 'hello');
        await key(tester, core, LogicalKey.enter);
        expect((await end)['text'], 'said hello');

        final level = core.messages.firstWhere((m) => m['type'] == 'model');
        await type(tester, core, '/thinking');
        await tester.sendKeyEvent(
          const KeyboardEvent(logicalKey: LogicalKey.keyJ, modifiers: ModifierKeys(ctrl: true)),
        );
        await type(tester, core, 'high');
        await key(tester, core, LogicalKey.enter);
        expect((await level)['level'], 'high');
      });
    });

    test('choices that fail close the popup and show the error', () async {
      await testPopup((tester, core) async {
        await type(tester, core, '/broken ', until: 'choices');
        expect(rows(tester), isEmpty);
        expect(tester.terminalState, containsText('error: /broken: no list today'));
      });
    });

    test('a command that takes nothing shows nothing', () async {
      await testPopup((tester, core) async {
        await type(tester, core, '/new ', until: 'commands');
        expect(rows(tester), isEmpty);
      });
    });

    test('the commands of den show their values too, and take nothing else', () async {
      await testPopup((tester, core) async {
        Future<void> clear() =>
            tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyC, modifiers: ModifierKeys(ctrl: true)));
        await type(tester, core, '/thinking ', until: 'commands');
        expect(rows(tester).take(2), ['off  Answer without thinking', 'minimal  Think as little as possible']);
        await type(tester, core, 'hi');
        final set = core.messages.firstWhere((m) => m['type'] == 'model');
        await key(tester, core, LogicalKey.enter);
        expect((await set)['level'], 'high');

        await type(tester, core, '/theme latte', until: 'commands');
        expect(rows(tester), ['→ catppuccin-latte  for a light terminal']);
        await clear();
        await type(tester, core, '/name ', until: 'commands');
        expect(rows(tester), ['<text>  The name, such as fix the footer']);
        await clear();

        await type(tester, core, '/model echo');
        await key(tester, core, LogicalKey.enter);
        expect(tester.terminalState, containsText('error: /model does not accept "echo"; it takes no argument'));
        expect(tester.terminalState, isNot(containsText('switch the model')));
      });
    });
  });
}
