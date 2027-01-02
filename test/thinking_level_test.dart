import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// A provider that answers with the thinking level of the request.
const _levelProvider = r'''
  den.provider({ name = "level", context_window = 1000, stream = function(request, emit)
    emit({ type = "text", text = tostring(request.level) })
  end })
''';

Future<String?> _ask(Core core, String prompt) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': prompt});
  return (await end)['text'] as String?;
}

void main() {
  test('the provider request carries the thinking level, medium by default', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'level', extensions: [h.extension('level', _levelProvider)]);

    expect(core.info['level'], 'medium');
    expect(await _ask(core, 'one'), 'medium');

    core.send({'type': 'level', 'level': 'high'});
    expect(await _ask(core, 'two'), 'high');
  });

  test('a level change appends a model entry and tells the client', () async {
    final h = Harness.create();
    final core = await h.core();
    final told = core.messages.firstWhere((m) => m['type'] == 'model');

    core.send({'type': 'level', 'level': 'xhigh'});

    expect(await told, {'type': 'model', 'provider': 'echo', 'model': null, 'level': 'xhigh'});
    final entry = h.entries.last;
    expect(entry['type'], 'model');
    expect(entry['data'], {'provider': 'echo', 'model': null, 'level': 'xhigh'});
  });

  test('a level change during a turn waits for the turn; its model entry comes after the turn', () async {
    final h = Harness.create();
    final slow = h.extension('slow', r'''
      den.provider({ name = "slow", context_window = 1000, stream = function(request, emit)
        den.sleep(200)
        emit({ type = "text", text = tostring(request.level) })
      end })
    ''');
    final core = await h.core(provider: 'slow', extensions: [slow]);
    final told = core.messages.firstWhere((m) => m['type'] == 'model');
    final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');

    core.send({'type': 'prompt', 'text': 'one'});
    await Future<void>.delayed(const Duration(milliseconds: 50));
    core.send({'type': 'level', 'level': 'high'});

    expect((await end)['text'], 'medium');
    await told;
    expect(h.entries.map((e) => e['type']).last, 'model');
  });

  test('an unknown level is an error and changes nothing', () async {
    final h = Harness.create();
    final core = await h.core();
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    core.send({'type': 'level', 'level': 'max'});

    expect((await error)['message'], contains('max'));
    expect(core.info['level'], 'medium');
    expect(h.entries.where((e) => e['type'] == 'model'), isEmpty);
  });

  test('a resumed session continues on the level of its last model entry', () async {
    final h = Harness.create();
    final ext = h.extension('level', _levelProvider);
    final first = await h.core(provider: 'level', extensions: [ext]);
    first.send({'type': 'level', 'level': 'low'});
    first.send({'type': 'level', 'level': 'off'});
    await _ask(first, 'one');
    final id = h.logFile.uri.pathSegments.last.replaceAll('.jsonl', '');
    await first.close();

    final resumed = await h.core(provider: 'level', extensions: [ext], resume: id);

    expect(resumed.info['level'], 'off');
    expect(await _ask(resumed, 'two'), 'off');
  });
}
