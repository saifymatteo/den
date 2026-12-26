import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Asks the core for its commands: name to description.
Future<Map<Object?, Object?>> commands(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'commands');
  core.send({'type': 'commands'});
  return {for (final c in (await reply)['commands'] as List) (c as Map)['name']: c['description']};
}

void main() {
  test('commands lists the core commands and the extension commands, sorted', () async {
    final h = Harness.create();
    final ext = h.extension('hello', '''
      den.command("hello", function() return "hi" end, { description = "Say hi" })
      den.command("plain", function() return "hi" end)
    ''');
    final core = await h.core(extensions: [ext]);

    final all = await commands(core);
    expect(all['new'], 'Start a new session');
    expect(all['hello'], 'Say hi');
    expect(all['plain'], isNull);
    final names = all.keys;
    expect(names, containsAll(['compact', 'hello', 'name', 'new', 'resume', 'claude-code-status']));
    expect(names, [...names]..sort((a, b) => '$a'.compareTo('$b')));
  });

  test('an extension cannot register the core command name', () async {
    final h = Harness.create();
    final ext = h.extension('dup', 'den.command("name", function() return "x" end)');

    await expectLater(
      h.core(extensions: [ext]),
      throwsA(predicate((e) => '$e'.contains('command "name" already exists'))),
    );
  });
}
