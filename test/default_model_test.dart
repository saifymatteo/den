import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Two providers that answer with their own name and the model.
const _providers = r'''
  for _, name in ipairs({ "first", "second" }) do
    den.provider({ name = name, context_window = 1000, stream = function(request, emit)
      emit({ type = "text", text = name .. " " .. tostring(request.model) })
    end })
  end
''';

void main() {
  test('with no provider, a new session starts on the last model of the newest session', () async {
    final h = Harness.create();
    final ext = h.extension('two', _providers);
    final old = await h.core(provider: 'first', extensions: [ext]);
    final told = old.messages.firstWhere((m) => m['type'] == 'model');
    old.send({'type': 'model', 'provider': 'second', 'model': 'big'});
    await told;

    final other = Directory('${h.root.path}/other')..createSync();
    final core = await h.core(provider: null, cwd: other.path, extensions: [ext]);

    expect(core.info, allOf(containsPair('provider', 'second'), containsPair('model', 'big')));
  });

  test('the last model survives a session that never changed it', () async {
    final h = Harness.create();
    final ext = h.extension('two', _providers);
    final old = await h.core(provider: 'first', extensions: [ext]);
    final told = old.messages.firstWhere((m) => m['type'] == 'model');
    old.send({'type': 'model', 'provider': 'second', 'model': 'big'});
    await told;

    for (var start = 0; start < 3; start++) {
      final core = await h.core(provider: null, extensions: [ext]);
      expect(
        core.info,
        allOf(containsPair('provider', 'second'), containsPair('model', 'big')),
        reason: 'start $start',
      );
    }
  });

  test('a session that never set a model resumes on its provider', () async {
    final h = Harness.create();
    final ext = h.extension('two', _providers);
    final old = await h.core(provider: 'second', extensions: [ext]);
    await old.close();

    final core = await h.core(provider: null, resume: old.log.sessionId, extensions: [ext]);

    expect(core.info, containsPair('provider', 'second'));
  });

  test('with no provider and no session, the error lists the known providers', () async {
    final h = Harness.create();

    await expectLater(
      h.core(provider: null),
      throwsA(isA<StateError>().having((e) => e.message, 'message', allOf(contains('--provider'), contains('echo')))),
    );
  });

  test('a last provider that is no longer loaded gives a clear error', () async {
    final h = Harness.create();
    await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);

    await expectLater(
      h.core(provider: null),
      throwsA(isA<StateError>().having((e) => e.message, 'message', contains('unknown provider "first"'))),
    );
  });

  test('an interactive den starts without a provider: a prompt says what to do, and /model selects one', () async {
    final h = Harness.create();
    final core = await h.core(provider: null, interactive: true);
    expect(core.info, containsPair('provider', null));
    expect(core.info['warnings'], [contains('/model')]);

    final seen = <Map<String, Object?>>[];
    core.messages.listen(seen.add);
    Future<void> prompt(String text) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': text});
      await end;
    }

    await prompt('hi');
    expect(seen.where((m) => m['type'] == 'error').single['message'], contains('/model'));
    expect(h.entries.where((e) => e['type'] == 'user'), isEmpty);
    core.send({'type': 'command', 'name': 'reload', 'args': ''});
    expect((await core.messages.firstWhere((m) => m['type'] == 'command_end'))['text'], startsWith('Reloaded'));

    h.script([
      {'text': 'Hello.'},
    ]);
    core.send({'type': 'model', 'provider': 'echo', 'model': null});
    await prompt('hi');
    expect(seen.last, containsPair('text', 'Hello.'));

    final next = await h.core(provider: null, interactive: true);
    expect(next.info, containsPair('provider', 'echo'));
  });

  test('an interactive den starts when the last provider is gone, but not when --provider names a wrong one', () async {
    final h = Harness.create();
    await h.core(provider: 'first', extensions: [h.extension('two', _providers)]);

    final core = await h.core(provider: null, interactive: true);
    expect(core.info, containsPair('provider', null));
    expect(core.info['warnings'], [contains('"first"'), contains('/model')]);
    await expectLater(h.core(provider: 'wrong', interactive: true), throwsStateError);
  });

  test('with no model set, the model that answered becomes the session model', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'one',
          'usage': {'model': 'echo-big-5'},
        },
        {
          'text': 'two',
          'usage': {'model': 'echo-big-5'},
        },
      ]);
    final core = await h.core();
    final told = core.messages.firstWhere((m) => m['type'] == 'model');

    for (final text in ['hi', 'again']) {
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': text});
      await end;
    }

    expect(await told, containsPair('model', 'echo-big-5'));
    expect(core.info['model'], 'echo-big-5');
    final types = [for (final e in h.entries) e['type']];
    expect(types.where((t) => t == 'model'), hasLength(1), reason: 'pinned once');
    expect(types.indexOf('model'), types.indexOf('assistant') + 1, reason: 'after the first reply');
  });

  test('a set model stays when another model answers', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'one',
          'usage': {'model': 'echo-big-5'},
        },
      ]);
    final core = await Core.start(
      CoreOptions(dataDir: h.dataDir, cwd: h.workDir, provider: 'echo', model: 'echo-1', env: h.env),
    );
    addTearDown(core.close);
    final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'hi'});
    await end;

    expect(core.info['model'], 'echo-1');
    final models = [
      for (final e in h.entries)
        if (e['type'] == 'model') (e['data'] as Map)['model'],
    ];
    expect(models, ['echo-1'], reason: 'the start logs the set model; the answer adds none');
  });
}
