import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// Sends [message] and returns the text of the next error.
Future<Object?> _errorOf(Core core, Map<String, Object?> message) async {
  final error = core.messages.firstWhere((m) => m['type'] == 'error');
  core.send(message);
  return (await error.timeout(const Duration(seconds: 5)))['message'];
}

void main() {
  test('after a command without a name, a prompt gets its answer and the core closes', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Still here.'},
      ]);
    final core = await h.core();

    await _errorOf(core, {'type': 'command'});

    final seen = await prompt(core, 'hello').timeout(const Duration(seconds: 5));
    expect(seen.last, {'type': 'turn_end', 'text': 'Still here.', 'stop_reason': 'end_turn'});
    await core.close().timeout(const Duration(seconds: 5));
  });

  test(
    'a client message with a missing or wrong field gives an error that names the field, and changes nothing',
    () async {
      final h = Harness.create()
        ..script([
          {'text': 'Still here.'},
        ]);
      final core = await h.core();
      final places = [
        {'id': 'changes/files', 'visible': false},
      ];
      final placed = core.messages.firstWhere((m) => m['type'] == 'widget_places');
      core.send({'type': 'widgets', 'set': places});
      await placed;

      const option = {'extension': 'den', 'key': 'theme', 'value': 'den'};
      for (final (message, field) in <(Map<String, Object?>, String)>[
        ({}, 'type'),
        ({'type': 7}, 'type'),
        ({'type': 'prompt'}, 'text'),
        ({'type': 'prompt', 'text': 7}, 'text'),
        ({'type': 'command'}, 'name'),
        ({'type': 'command', 'name': 7}, 'name'),
        ({'type': 'command', 'name': 'name', 'args': 7}, 'args'),
        ({'type': 'key'}, 'key'),
        ({'type': 'key', 'key': 7}, 'key'),
        ({'type': 'level'}, 'level'),
        ({'type': 'level', 'level': 7}, 'level'),
        ({'type': 'model'}, 'provider'),
        ({'type': 'model', 'provider': 7}, 'provider'),
        ({'type': 'model', 'provider': 'echo', 'model': 7}, 'model'),
        ({'type': 'tree', 'go': 7}, 'go'),
        ({'type': 'tree', 'go': 'x', 'summarize': 'yes'}, 'summarize'),
        ({'type': 'extensions', 'set': 7}, 'set'),
        (
          {
            'type': 'extensions',
            'set': {'web': 'on'},
          },
          'set.web',
        ),
        ({'type': 'settings', 'set': 7}, 'set'),
        (
          {
            'type': 'settings',
            'set': [option, 7],
          },
          'set[1]',
        ),
        for (final name in option.keys)
          (
            {
              'type': 'settings',
              'set': [
                {...option}..remove(name),
              ],
            },
            'set[0].$name',
          ),
        ({'type': 'widgets'}, 'set'),
        (
          {
            'type': 'widgets',
            'set': [
              {'visible': true},
            ],
          },
          'set[0].id',
        ),
        (
          {
            'type': 'widgets',
            'set': [
              {'id': 'changes/files', 'visible': 'yes'},
            ],
          },
          'set[0].visible',
        ),
      ]) {
        final type = message['type'];
        final prefix = type is String ? 'client message $type: ' : 'client message: ';
        expect(await _errorOf(core, message), startsWith('$prefix$field must '), reason: '$message');
      }

      expect(core.info['widget_places'], places);
      final seen = await prompt(core, 'hello').timeout(const Duration(seconds: 5));
      expect(seen.map((m) => m['type']), isNot(contains('error')));
      expect(seen.last['text'], 'Still here.');
    },
  );

  test('queued work that cannot write the log reports it, and the work after it runs', () async {
    final h = Harness.create()..script([]);
    // Not `h.core`: its close at the end of the test would fail on the closed log.
    final core = await Core.start(CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'echo', env: h.env));
    core.log.close(); // Each write to the log fails from here on.

    expect(await _errorOf(core, {'type': 'level', 'level': 'high'}), contains('File closed'));

    // The turn needs the log too, so it fails; but it ran, and the client learns that it ended.
    final seen = await prompt(core, 'hello').timeout(const Duration(seconds: 5));
    expect(seen.map((m) => m['type']), containsAllInOrder(['error', 'turn_end']));
    final closed = core.close().then<void>((_) {}, onError: (Object e) => expect(e, isA<FileSystemException>()));
    await closed.timeout(const Duration(seconds: 5));
  });
}
