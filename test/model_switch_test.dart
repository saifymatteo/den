import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Two providers that answer with their own name, and a `model` handler that
/// records each event in a status item.
const _providers = r'''
  for _, name in ipairs({ "first", "second" }) do
    den.provider({ name = name, context_window = 1000, stream = function(request, emit)
      emit({ type = "text", text = name .. " " .. tostring(request.model) })
    end })
  end
  den.on("model", function(e)
    den.ui.status("seen", e.provider .. " " .. tostring(e.model) .. " " .. e.level)
  end)
''';

Future<String?> _ask(Core core, String prompt) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': prompt});
  return (await end)['text'] as String?;
}

void main() {
  test('a model message switches the provider and the model from the next turn', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    expect(await _ask(core, 'one'), 'first nil');
    final told = core.messages.firstWhere((m) => m['type'] == 'model');

    core.send({'type': 'model', 'provider': 'second', 'model': 'big'});

    expect(await told, {'type': 'model', 'provider': 'second', 'model': 'big', 'level': 'medium'});
    expect(await _ask(core, 'two'), 'second big');
    expect(core.info['provider'], 'second');
    expect(core.info['status'], {'seen': 'second big medium'});
    expect(h.entries.where((e) => e['type'] == 'model').single['data'], {
      'provider': 'second',
      'model': 'big',
      'level': 'medium',
    });
  });

  test('a level change also fires the model event', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    final seen = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'seen');

    core.send({'type': 'level', 'level': 'high'});

    expect((await seen)['text'], 'first nil high');
  });

  test('an unknown provider is an error and changes nothing', () async {
    final h = Harness.create();
    final core = await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    core.send({'type': 'model', 'provider': 'nope'});

    expect((await error)['message'], contains('nope'));
    expect(core.info['provider'], 'first');
    expect(h.entries.where((e) => e['type'] == 'model'), isEmpty);
  });
}
