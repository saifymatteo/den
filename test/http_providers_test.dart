import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/fake_anthropic.dart' show FakeAnthropic;
import 'support/fake_openai.dart';
import 'support/harness.dart';

const _key = testKey;

/// One openai-completions entry for [up].
Map<String, Object?> _entry(FakeOpenAI up, {Object? models, String apiKey = r'$LOCAL_KEY'}) => {
  'api': 'openai-completions',
  'baseUrl': up.url,
  'apiKey': apiKey,
  'headers': {'X-Title': 'den'},
  'models': ?models,
};

const _oneModel = [
  {'id': 'm1', 'name': 'Model One', 'contextWindow': 32000},
];

Future<List<Object?>> _models(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'models');
  core.send({'type': 'models'});
  return (await reply)['models'] as List<Object?>;
}

void main() {
  test('a streamed reply reaches den with its usage; the request has the key, headers and history', () async {
    final h = Harness.create(context: false);
    final up = await FakeOpenAI.start([
      ChatReply([textChunk('Hello '), textChunk('there!'), finishChunk('stop'), usageChunk(120, 7, cached: 100)]),
    ]);
    providersFile(h, {'local': _entry(up, models: _oneModel)});

    final (code, out, err) = await h.cli(['--provider', 'local', '--meter', '-p', 'Say hi.']);

    expect(code, 0, reason: err);
    expect(out, 'Hello there!\n');
    expect(err, 'meter: 127 / 32000 tokens\n');
    final usage = (h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map)['usage'];
    expect(usage, {'input': 20, 'output': 7, 'cache_read': 100, 'cache_write': 0});
    final chat = up.chats.single;
    expect(chat.headers['authorization'], 'Bearer $_key');
    expect(chat.headers['x-title'], 'den');
    final body = chat.body as Map;
    expect(body['model'], 'm1');
    expect(body['stream'], true);
    expect(body['stream_options'], {'include_usage': true});
    expect((body['messages'] as List).first, containsPair('role', 'system'));
    expect((body['messages'] as List).last, {'role': 'user', 'content': 'Say hi.'});
    expect((body['tools'] as List).map((t) => (t as Map)['function']['name']), containsAll(['read', 'bash']));
  });

  test('a streamed tool call runs, and the next request replays the call and its result', () async {
    final h = Harness.create()..file('notes.txt', 'The word is PAPAYA.');
    final up = await FakeOpenAI.start([
      ChatReply([
        textChunk('Reading.'),
        toolChunk(0, id: 'call_1', name: 'read', arguments: '{"pa'),
        toolChunk(0, arguments: 'th": "notes.txt"}'),
        finishChunk('tool_calls'),
      ]),
      ChatReply([textChunk('It says PAPAYA.'), finishChunk('stop')]),
    ]);
    providersFile(h, {'local': _entry(up, models: _oneModel)});

    final (code, out, err) = await h.cli(['--provider', 'local', '-p', 'Read notes.txt.']);

    // A message of an extension joins the prompt, with a blank line between them.
    final asked = ((up.chats.first.body as Map)['messages'] as List).last as Map;
    expect(asked['content'], startsWith("Read notes.txt.\n\nToday's date: "));

    expect(code, 0, reason: err);
    expect(out, 'It says PAPAYA.\n');
    expect(h.entries.singleWhere((e) => e['type'] == 'tool_call')['data'], {
      'id': 'call_1',
      'name': 'read',
      'input': {'path': 'notes.txt'},
    });
    final messages = (up.chats[1].body as Map)['messages'] as List;
    expect(messages.sublist(2), [
      {
        'role': 'assistant',
        'content': 'Reading.',
        'tool_calls': [
          {
            'id': 'call_1',
            'type': 'function',
            'function': {'name': 'read', 'arguments': '{"path":"notes.txt"}'},
          },
        ],
      },
      {'role': 'tool', 'tool_call_id': 'call_1', 'content': 'The word is PAPAYA.'},
    ]);
  });

  test('an upstream error fails the turn with its status and message', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start([
      const ChatReply.error(429, '{"error":{"message":"Rate limit reached","type":"rate_limit"}}'),
    ]);
    providersFile(h, {'local': _entry(up, models: _oneModel)});

    final (code, _, err) = await h.cli(['--provider', 'local', '-p', 'hi']);

    expect(code, isNot(0));
    expect(err, contains('local: upstream status 429: Rate limit reached'));
  });

  test('the model list comes from GET <baseUrl>/models; classifier models are skipped', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start(
      [],
      models: {
        'object': 'list',
        'data': [
          {'id': 'gpt-a', 'object': 'model', 'context_length': 64000},
          {'id': 'judge', 'object': 'model', 'type': 'classifier'},
          {'id': 'gpt-b', 'object': 'model'},
        ],
      },
    );
    providersFile(h, {'local': _entry(up)});
    final core = await h.core();

    final models = await _models(core);

    expect(models.where((m) => (m as Map)['provider'] == 'local'), [
      {'provider': 'local', 'model': 'gpt-a', 'context_window': 64000},
      {'provider': 'local', 'model': 'gpt-b'},
    ]);
    expect(up.received.single.headers['authorization'], 'Bearer $_key');
  });

  test('a models list in the entry replaces the endpoint list', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start([]);
    providersFile(h, {
      'local': _entry(
        up,
        models: [
          ..._oneModel,
          {'id': 'judge', 'type': 'classifier'},
          {'id': 'm2'},
        ],
      ),
    });
    final core = await h.core();

    final models = await _models(core);

    expect(models.where((m) => (m as Map)['provider'] == 'local'), [
      {'provider': 'local', 'model': 'm1', 'name': 'Model One', 'context_window': 32000},
      {'provider': 'local', 'model': 'm2'},
    ]);
    expect(up.received, isEmpty);
  });

  test('an unsupported api and a literal key give clear errors and never print the key', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start([]);
    providersFile(h, {
      'odd': {..._entry(up, models: _oneModel), 'api': 'google-generative-ai'},
      'literal': _entry(up, models: _oneModel, apiKey: _key),
    });

    final (oddCode, _, oddErr) = await h.cli(['--provider', 'odd', '-p', 'hi']);
    final (litCode, litOut, litErr) = await h.cli(['--provider', 'literal', '-p', 'hi']);

    expect(oddCode, isNot(0));
    expect(
      oddErr,
      contains('odd: api "google-generative-ai" is not supported; use anthropic-messages, openai-completions'),
    );
    expect(litCode, isNot(0));
    expect(litErr, contains(r'literal: apiKey must be $NAME or !command; a literal key is rejected'));
    expect('$litOut$litErr', isNot(contains(_key)));
    expect(up.received, isEmpty);
  });

  test('an apiKey command with empty output gives a clear error and sends nothing', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start([ChatReply.error(401, 'no key')]);
    // `exit 0` prints nothing and succeeds in both sh and cmd.exe.
    providersFile(h, {'empty': _entry(up, models: _oneModel, apiKey: '!exit 0')});

    final (code, _, err) = await h.cli(['--provider', 'empty', '-p', 'hi']).timeout(const Duration(seconds: 10));

    expect(code, isNot(0));
    expect(err, contains('empty: the apiKey command printed nothing'));
    expect(up.received, isEmpty);
  });

  test('a bad providers.json shows in a status item, and den still starts', () async {
    final h = Harness.create();
    final up = await FakeOpenAI.start([]);
    providersFile(h, {});
    File('${h.vars['HOME']}/.den/providers.json').writeAsStringSync('{"providers": ');

    final core = await h.core();

    expect(core.info['status'], {'http-providers': startsWith('cannot read ')});
    expect(up.received, isEmpty);
  });

  test('the key never reaches output, errors or the event log, also from a !command', () async {
    final h = Harness.create()..file('notes.txt', 'text');
    const cmdKey = 'sk-from-command-987654';
    final up = await FakeOpenAI.start([
      ChatReply([toolChunk(0, id: 'c1', name: 'read', arguments: '{"path":"notes.txt"}'), finishChunk('tool_calls')]),
      ChatReply.error(401, '{"error":{"message":"Incorrect API key provided: $_key"}}'),
      ChatReply.error(500, 'upstream says $cmdKey'),
    ]);
    final claude = await FakeAnthropic.start([
      ChatReply.error(
        401,
        '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key $_key"}}',
      ),
    ]);
    providersFile(h, {
      'env': _entry(up, models: _oneModel),
      'cmd': _entry(up, models: _oneModel, apiKey: '!echo $cmdKey'),
      'claude': {'api': 'anthropic-messages', 'baseUrl': claude.url, 'apiKey': r'$LOCAL_KEY', 'models': _oneModel},
    });

    final (c1, out1, err1) = await h.cli(['--provider', 'env', '-p', 'Read notes.txt.']);
    final (c2, out2, err2) = await h.cli(['--provider', 'cmd', '-p', 'hi']);
    final (c3, out3, err3) = await h.cli(['--provider', 'claude', '-p', 'hi']);

    expect([c1, c2, c3], everyElement(isNot(0)));
    expect(err1, contains('upstream status 401'));
    expect(err3, contains('upstream status 401: invalid x-api-key [redacted]'));
    expect(up.chats.last.headers['authorization'], 'Bearer $cmdKey');
    expect(claude.received.single.headers['x-api-key'], _key);
    final logs = [
      for (final f in Directory('${h.dataDir}/sessions').listSync().whereType<File>()) f.readAsStringSync(),
    ].join();
    for (final text in [out1, err1, out2, err2, out3, err3, logs]) {
      expect(text, isNot(contains(_key)));
      expect(text, isNot(contains(cmdKey)));
    }
  });

  test('a key at the cut of a long error body leaves no part of it', () async {
    final h = Harness.create();
    // The 500 bytes that den shows end inside the key.
    final up = await FakeOpenAI.start([ChatReply.error(500, '${'x' * 490}$_key and more')]);
    providersFile(h, {'local': _entry(up, models: _oneModel)});

    final (code, _, err) = await h.cli(['--provider', 'local', '-p', 'hi']);

    expect(code, isNot(0));
    expect(err, contains('upstream status 500: xxx'));
    expect(err, isNot(contains(_key.substring(0, 4))));
  });

  test('an endpoint gets the full neutral history another provider wrote', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'thinking': 'Let me look.',
          'text': 'Reading.',
          'tool_calls': [
            {
              'id': 'c1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final up = await FakeOpenAI.start([
      ChatReply([textChunk('Continued.'), finishChunk('stop')]),
    ]);
    providersFile(h, {'local': _entry(up, models: _oneModel)});
    final core = await h.core();
    Future<String?> ask(String text) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': text});
      return (await end)['text'] as String?;
    }

    await ask('read a.txt');
    core.send({'type': 'model', 'provider': 'local', 'model': 'm1'});

    expect(await ask('next'), 'Continued.');
    final messages = (up.chats.single.body as Map)['messages'] as List;
    expect(messages.map((m) => (m as Map)['role']), ['system', 'user', 'assistant', 'tool', 'assistant', 'user']);
    expect(jsonEncode(messages), isNot(contains('Let me look')));
  });

  group("pi's models.json and auth.json (ADR 0006)", () {
    /// Writes pi's [models] and [auth] into `<home>/.pi/agent`, the home of [providersFile].
    void piFiles(Harness h, Map<String, Object?> models, [Map<String, Object?>? auth]) {
      final dir = Directory('${h.root.path}/home/.pi/agent')..createSync(recursive: true);
      File('${dir.path}/models.json').writeAsStringSync(jsonEncode({'providers': models}));
      if (auth != null) File('${dir.path}/auth.json').writeAsStringSync(jsonEncode(auth));
    }

    Future<String> ask(Harness h, String provider) async {
      final (code, out, err) = await h.cli(['--provider', provider, '-p', 'Hi.']);
      expect(code, 0, reason: err);
      return out;
    }

    test('an entry only in pi works, with its key from auth.json and the api of its model', () async {
      final h = Harness.create();
      final up = await FakeOpenAI.start([
        ChatReply([textChunk('From pi.'), finishChunk('stop')]),
      ]);
      providersFile(h, {});
      piFiles(
        h,
        {
          'omlx': {
            'baseUrl': up.url,
            'models': [
              {'id': 'm1', 'api': 'openai-completions', 'contextWindow': 32000},
            ],
          },
        },
        {
          'omlx': {'type': 'api_key', 'key': 'pi-literal-key-123456'},
        },
      );

      expect(await ask(h, 'omlx'), 'From pi.\n');
      expect(up.chats.single.headers['authorization'], 'Bearer pi-literal-key-123456');
    });

    test("den's file completes a pi entry field by field; an oauth access token is the key", () async {
      final h = Harness.create();
      final up = await FakeOpenAI.start([
        ChatReply([textChunk('Routed.'), finishChunk('stop')]),
      ]);
      providersFile(h, {
        'router': {'api': 'openai-completions', 'baseUrl': up.url},
      });
      piFiles(
        h,
        {
          'router': {
            'models': [
              {'id': 'r1'},
            ],
          },
        },
        {
          'router': {'type': 'oauth', 'access': 'router-access-abcdef', 'refresh': 'x', 'expires': 4102444800000},
        },
      );

      expect(await ask(h, 'router'), 'Routed.\n');
      expect(up.chats.single.headers['authorization'], 'Bearer router-access-abcdef');
      expect((up.chats.single.body as Map)['model'], 'r1');
    });

    test(
      r'a literal apiKey and ${NAME} work in the pi file; a pi-only override with no baseUrl is skipped quietly',
      () async {
        final h = Harness.create();
        final up = await FakeOpenAI.start([
          ChatReply([textChunk('A.'), finishChunk('stop')]),
          ChatReply([textChunk('B.'), finishChunk('stop')]),
        ]);
        providersFile(h, {});
        piFiles(h, {
          'lit': {'api': 'openai-completions', 'baseUrl': up.url, 'apiKey': 'literal-pi-key-000', 'models': _oneModel},
          'braced': {'api': 'openai-completions', 'baseUrl': up.url, 'apiKey': r'${LOCAL_KEY}', 'models': _oneModel},
          'anthropic': {'baseUrl': 'https://proxy.example.com/v1'},
          'overrides': {
            'modelOverrides': {
              'x': {'contextWindow': 1},
            },
          },
        });

        expect(await ask(h, 'lit'), 'A.\n');
        expect(await ask(h, 'braced'), 'B.\n');
        expect(up.chats.map((c) => c.headers['authorization']), ['Bearer literal-pi-key-000', 'Bearer $_key']);
        final (code, out, err) = await h.cli(['--provider', 'anthropic', '-p', 'Hi.']);
        expect(code, isNot(0));
        expect(err, isNot(contains('baseUrl')), reason: 'skipped, not registered broken');
        expect(err, contains('anthropic'));
      },
    );

    test('"pi": false in den\'s file turns the import off; PI_CODING_AGENT_DIR moves it', () async {
      final h = Harness.create();
      final up = await FakeOpenAI.start([
        ChatReply([textChunk('Moved.'), finishChunk('stop')]),
      ]);
      providersFile(h, {});
      final home = '${h.root.path}/home';
      File('$home/.den/providers.json').writeAsStringSync(jsonEncode({'pi': false, 'providers': {}}));
      piFiles(h, {
        'omlx': {'api': 'openai-completions', 'baseUrl': up.url, 'apiKey': r'$LOCAL_KEY', 'models': _oneModel},
      });
      final (code, _, _) = await h.cli(['--provider', 'omlx', '-p', 'Hi.']);
      expect(code, isNot(0));

      File('$home/.den/providers.json').writeAsStringSync(jsonEncode({'providers': {}}));
      Directory('$home/.pi/agent').renameSync('$home/elsewhere');
      h.vars['PI_CODING_AGENT_DIR'] = '$home/elsewhere';
      expect(await ask(h, 'omlx'), 'Moved.\n');
    });

    test("a literal key in den's own file is still rejected", () async {
      final h = Harness.create();
      final up = await FakeOpenAI.start([]);
      providersFile(h, {'local': _entry(up, models: _oneModel, apiKey: 'literal-den-key-999')});
      final (code, _, err) = await h.cli(['--provider', 'local', '-p', 'Hi.']);
      expect(code, isNot(0));
      expect(err, contains('literal key is rejected'));
      expect(err, isNot(contains('literal-den-key-999')));
    });
  });
}
