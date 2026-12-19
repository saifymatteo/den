import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Asks the core for the names of its commands.
Future<List<Object?>> commands(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'commands');
  core.send({'type': 'commands'});
  return (await reply)['commands'] as List;
}

void main() {
  test('commands lists the core commands and the extension commands, sorted', () async {
    final h = Harness.create();
    final ext = h.extension('hello', 'den.command("hello", function() return "hi" end)');
    final core = await h.core(extensions: [ext]);

    final names = await commands(core);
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
