import 'package:den/den.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

Future<void> _command(Core core, String name) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': ''});
  await done;
}

void main() {
  const failed = 'error: provider echo: echo: the script has no reply 1';

  test('an error says whether it ended a turn, and only such a one shows again after a resume', () async {
    final h = Harness.create()..script([]);
    final ext = h.extension('bad', 'den.on("before_turn", function() error("no memory", 0) end)');
    final core = await h.core(extensions: [ext]);
    await prompt(core, 'hello');
    await _command(core, 'nope');
    expect(
      [
        for (final e in h.entries)
          if (e['type'] == 'error') (e['data'] as Map)['ends_turn'],
      ],
      [null, true, null],
      reason: 'the handler, the turn, the command',
    );
    final id = core.log.sessionId;
    await core.close();

    final resumed = await h.core(resume: id);
    await testNocterm('resumed', (tester) async {
      await tester.pumpComponent(DenTui(messages: resumed.messages, send: resumed.send, info: resumed.info));
      expect(tester.terminalState, containsText('┃ hello'));
      expect(tester.terminalState, containsText(failed));
      expect(tester.terminalState, isNot(containsText('no memory')));
      expect(tester.terminalState, isNot(containsText('/nope')));
    });
  });
}
