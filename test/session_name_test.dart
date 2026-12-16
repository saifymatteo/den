import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Sends `/name <text>` and waits for the end of the command.
Future<void> name(Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': 'name', 'args': text});
  await done;
}

void main() {
  test('/name appends a name entry; the latest name wins', () async {
    final h = Harness.create();
    final core = await h.core();
    expect(core.info, containsPair('name', null));

    await name(core, 'first try');
    await name(core, 'fix the footer');

    final names = h.entries.where((e) => e['type'] == 'name').map((e) => (e['data'] as Map)['name']);
    expect(names, ['first try', 'fix the footer']);
    expect(core.info['name'], 'fix the footer');
  });

  test('the derived history ignores a name entry', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final core = await h.core();
    final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'hello'});
    await done;

    await name(core, 'greeting');

    expect(deriveHistory(core.log.entries).map((m) => m['role']), ['user', 'assistant']);
  });

  test('a name message tells clients the new name', () async {
    final core = await Harness.create().core();
    final message = core.messages.firstWhere((m) => m['type'] == 'name');

    await name(core, 'my session');

    expect(await message, {'type': 'name', 'name': 'my session'});
  });

  test('/name without text is an error', () async {
    final h = Harness.create();
    final core = await h.core();
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    await name(core, '');

    expect((await error)['message'], contains('/name'));
    expect(h.entries.where((e) => e['type'] == 'name'), isEmpty);
  });

  test('a resumed session keeps its name', () async {
    final h = Harness.create();
    final first = await h.core();
    await name(first, 'named');

    final resumed = await h.core(resume: first.log.sessionId);

    expect(resumed.info['name'], 'named');
  });
}
