import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/fake_anthropic.dart';
import 'support/fake_openai.dart' show FakeOpenAI, textChunk, finishChunk;
import 'support/harness.dart';
import 'support/long_session.dart';

/// One anthropic-messages entry for [up].
Map<String, Object?> _entry(FakeAnthropic up, {Object? models, String apiKey = r'$LOCAL_KEY'}) => {
  'api': 'anthropic-messages',
  'baseUrl': up.url,
  'apiKey': apiKey,
  'models': ?models,
};

const _oneModel = [
  {'id': 'claude-a', 'name': 'Claude A', 'contextWindow': 200000, 'reasoning': true},
];

Future<String?> _ask(Core core, String text) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': text});
  return (await end)['text'] as String?;
}

void main() {
  test('a streamed reply reaches den with its usage and cache fields; the request has the key and caching', () async {
    final h = Harness.create(context: false);
    final up = await FakeAnthropic.start([
      ChatReply([
        messageStart(input: 20, cacheRead: 100, cacheWrite: 30),
        ...textBlock(0, ['Hello ', 'there!']),
        ...messageEnd('end_turn', output: 7),
      ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});

    final (code, out, err) = await h.cli(['--provider', 'claude', '--meter', '-p', 'Say hi.']);

    expect(code, 0, reason: err);
    expect(out, 'Hello there!\n');
    expect(err, 'meter: 157 / 200000 tokens\n');
    final assistant = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(assistant['usage'], {'input': 20, 'output': 7, 'cache_read': 100, 'cache_write': 30});
    expect(assistant['stop_reason'], 'end_turn');
    final call = up.calls.single;
    expect(call.headers['x-api-key'], testKey);
    expect(call.headers['anthropic-version'], '2023-06-01');
    expect(call.headers['authorization'], isNull);
    final body = call.body as Map;
    expect(body['model'], 'claude-a');
    expect(body['stream'], true);
    expect(body['max_tokens'], isA<int>());
    // Two breakpoints: the system prompt (with the tools before it) and the last message.
    final system = body['system'] as List;
    expect(system.single, containsPair('cache_control', {'type': 'ephemeral'}));
    expect(body['messages'], [
      {
        'role': 'user',
        'content': [
          {
            'type': 'text',
            'text': 'Say hi.',
            'cache_control': {'type': 'ephemeral'},
          },
        ],
      },
    ]);
    expect((body['tools'] as List).map((t) => (t as Map)['name']), containsAll(['read', 'bash']));
    expect((body['tools'] as List).first, contains('input_schema'));
  });

  test('a resume, a new day, a reload, a fork and a compaction keep the start of each request', () async {
    final h = Harness.create();
    final up = await FakeAnthropic.start([
      for (var i = 0; i < longSessionRequests; i++)
        ChatReply([
          messageStart(),
          ...thinkingBlock(0, 'Thought $i.', 'sig-$i'),
          ...textBlock(1, ['Reply $i.']),
          ...messageEnd('end_turn'),
        ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});

    await longSession(h, provider: 'claude');

    expectStable([for (final call in up.calls) call.body! as Map<String, Object?>]);
  });

  test('thinking streams to den, and its signed block returns on the next call of the same provider', () async {
    final h = Harness.create()..file('notes.txt', 'The word is PAPAYA.');
    final up = await FakeAnthropic.start([
      ChatReply([
        messageStart(),
        ...thinkingBlock(0, 'I should read it.', 'sig-1'),
        ...textBlock(1, ['Reading.']),
        ...toolBlock(2, 'toolu_1', 'read', ['{"pa', 'th": "notes.txt"}']),
        ...messageEnd('tool_use'),
      ]),
      ChatReply([
        messageStart(),
        ...textBlock(0, ['It says PAPAYA.']),
        ...messageEnd('end_turn'),
      ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});

    final (code, out, err) = await h.cli(['--provider', 'claude', '-p', 'Read notes.txt.']);

    expect(code, 0, reason: err);
    expect(out, 'It says PAPAYA.\n');
    final first = h.entries.firstWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(first['thinking'], 'I should read it.');
    expect(h.entries.singleWhere((e) => e['type'] == 'tool_call')['data'], {
      'id': 'toolu_1',
      'name': 'read',
      'input': {'path': 'notes.txt'},
    });
    final messages = (up.calls[1].body as Map)['messages'] as List;
    expect(messages.sublist(1), [
      {
        'role': 'assistant',
        'content': [
          {'type': 'thinking', 'thinking': 'I should read it.', 'signature': 'sig-1'},
          {'type': 'text', 'text': 'Reading.'},
          {
            'type': 'tool_use',
            'id': 'toolu_1',
            'name': 'read',
            'input': {'path': 'notes.txt'},
          },
        ],
      },
      {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': 'toolu_1',
            'content': 'The word is PAPAYA.',
            'is_error': false,
            'cache_control': {'type': 'ephemeral'},
          },
        ],
      },
    ]);
  });

  test('a signed reply returns as fixed bytes: known fields only, and {} for a tool input that is not JSON', () async {
    final h = Harness.create();
    final tool = toolBlock(2, 'toolu_1', 'read', ['{"path": ']);
    (tool.first['content_block'] as Map)['caller'] = {'type': 'direct'};
    final text = textBlock(1, ['Reading.']);
    text.first['content_block'] = {'type': 'text', 'text': '', 'citations': null};
    final up = await FakeAnthropic.start([
      ChatReply([messageStart(), ...thinkingBlock(0, 'Hm.', 'sig-1'), ...text, ...tool, ...messageEnd('tool_use')]),
      ChatReply([
        messageStart(),
        ...textBlock(0, ['Done.']),
        ...messageEnd('end_turn'),
      ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});

    final (code, _, err) = await h.cli(['--provider', 'claude', '-p', 'go']);

    expect(code, 0, reason: err);
    final messages = (up.calls[1].body as Map)['messages'] as List;
    // jsonDecode keeps the order of the keys, so this compares the bytes that den sent.
    expect(
      jsonEncode(messages[1]),
      '{"content":[{"signature":"sig-1","thinking":"Hm.","type":"thinking"},{"text":"Reading.","type":"text"},'
      '{"id":"toolu_1","input":{},"name":"read","type":"tool_use"}],"role":"assistant"}',
    );
  });

  test('the signed thinking returns after a restart too; after a switch away and back it is gone', () async {
    final h = Harness.create();
    List<Map<String, Object?>> reply(String text, {bool thinks = false}) => [
      messageStart(),
      if (thinks) ...thinkingBlock(0, 'Hm.', 'sig-1'),
      ...textBlock(thinks ? 1 : 0, [text]),
      ...messageEnd('end_turn'),
    ];
    final up = await FakeAnthropic.start([
      ChatReply(reply('One.', thinks: true)),
      ChatReply(reply('Two.')),
      ChatReply(reply('Three.')),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});
    Future<Core> open([String? resume]) => h.core(provider: resume == null ? 'claude' : null, resume: resume);

    var core = await open();
    await _ask(core, 'one');
    await core.close();
    core = await open(core.log.sessionId);
    await _ask(core, 'two');
    expect(jsonEncode((up.calls[1].body as Map)['messages']), contains('sig-1'));

    for (final provider in ['echo', 'claude']) {
      final told = core.messages.firstWhere((m) => m['type'] == 'meter');
      core.send({'type': 'model', 'provider': provider, 'model': provider == 'echo' ? null : 'claude-a'});
      await told;
    }
    await core.close();
    core = await open(core.log.sessionId);
    await _ask(core, 'three');
    expect(jsonEncode((up.calls[2].body as Map)['messages']), isNot(contains('sig-1')));
  });

  test('the thinking level maps to adaptive thinking and effort; a model without reasoning gets neither', () async {
    final h = Harness.create();
    final end = [
      messageStart(),
      ...textBlock(0, ['ok']),
      ...messageEnd('end_turn'),
    ];
    final up = await FakeAnthropic.start([for (var i = 0; i < 4; i++) ChatReply(end)]);
    providersFile(h, {
      'claude': _entry(
        up,
        models: [
          ..._oneModel,
          {'id': 'plain'},
        ],
      ),
    });
    final core = await h.core(provider: 'claude');

    await _ask(core, 'one');
    core.send({'type': 'level', 'level': 'xhigh'});
    await _ask(core, 'two');
    core.send({'type': 'level', 'level': 'off'});
    await _ask(core, 'three');
    core.send({'type': 'model', 'provider': 'claude', 'model': 'plain'});
    core.send({'type': 'level', 'level': 'high'});
    await _ask(core, 'four');

    Map<String, Object?> thinkingOf(int n) {
      final body = up.calls[n].body as Map;
      return {'thinking': body['thinking'], 'output_config': body['output_config']};
    }

    expect(thinkingOf(0), {
      'thinking': {'type': 'adaptive', 'display': 'summarized'},
      'output_config': {'effort': 'medium'},
    });
    expect(thinkingOf(1), {
      'thinking': {'type': 'adaptive', 'display': 'summarized'},
      'output_config': {'effort': 'xhigh'},
    });
    expect(thinkingOf(2), {
      'thinking': null,
      'output_config': {'effort': 'low'},
    });
    expect(thinkingOf(3), {'thinking': null, 'output_config': null});
  });

  test('an upstream error fails the turn with its status and message; an error event too', () async {
    final h = Harness.create();
    final up = await FakeAnthropic.start([
      const ChatReply.error(529, '{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}'),
      ChatReply([
        messageStart(),
        {
          'type': 'error',
          'error': {'type': 'api_error', 'message': 'Internal server error'},
        },
      ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});

    final (code1, _, err1) = await h.cli(['--provider', 'claude', '-p', 'hi']);
    final (code2, _, err2) = await h.cli(['--provider', 'claude', '-p', 'hi']);

    expect([code1, code2], everyElement(isNot(0)));
    expect(err1, contains('claude: upstream status 529: Overloaded'));
    expect(err2, contains('claude: upstream error: Internal server error'));
  });

  test('the model list comes from GET <baseUrl>/v1/models with name, window and reasoning', () async {
    final h = Harness.create();
    final up = await FakeAnthropic.start(
      [],
      models: {
        'data': [
          {
            'id': 'claude-big',
            'type': 'model',
            'display_name': 'Claude Big',
            'max_input_tokens': 1000000,
            'capabilities': {
              'thinking': {
                'types': {
                  'adaptive': {'supported': true},
                },
              },
            },
          },
          {'id': 'claude-old', 'type': 'model', 'display_name': 'Claude Old'},
        ],
        'has_more': false,
      },
    );
    providersFile(h, {'claude': _entry(up)});
    final core = await h.core();

    final reply = core.messages.firstWhere((m) => m['type'] == 'models' && m['loading'] == null);
    core.send({'type': 'models'});
    final models = (await reply)['models'] as List;

    expect(models.where((m) => (m as Map)['provider'] == 'claude'), [
      {'provider': 'claude', 'model': 'claude-big', 'name': 'Claude Big', 'context_window': 1000000},
      {'provider': 'claude', 'model': 'claude-old', 'name': 'Claude Old'},
    ]);
    final list = up.received.single;
    expect(list.path, '/v1/models');
    expect(list.headers['x-api-key'], testKey);
  });

  test('a session switches from an openai-completions endpoint to an anthropic-messages endpoint', () async {
    final h = Harness.create()..file('a.txt', 'alpha');
    final openai = await FakeOpenAI.start([
      ChatReply([textChunk('From OpenAI.'), finishChunk('stop')]),
    ]);
    final up = await FakeAnthropic.start([
      ChatReply([
        messageStart(),
        ...textBlock(0, ['From Claude.']),
        ...messageEnd('end_turn'),
      ]),
    ]);
    providersFile(h, {
      'local': {
        'api': 'openai-completions',
        'baseUrl': openai.url,
        'apiKey': r'$LOCAL_KEY',
        'models': [
          {'id': 'm1'},
        ],
      },
      'claude': _entry(up, models: _oneModel),
    });
    final core = await h.core(provider: 'local');

    expect(await _ask(core, 'first'), 'From OpenAI.');
    core.send({'type': 'model', 'provider': 'claude', 'model': 'claude-a'});
    expect(await _ask(core, 'second'), 'From Claude.');

    final messages = (up.calls.single.body as Map)['messages'] as List;
    expect(messages.map((m) => (m as Map)['role']), ['user', 'assistant', 'user']);
    expect((messages[1] as Map)['content'], [
      {'type': 'text', 'text': 'From OpenAI.'},
    ]);
  });

  test('an endpoint gets the full neutral history another provider wrote, without its thinking', () async {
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
    final up = await FakeAnthropic.start([
      ChatReply([
        messageStart(),
        ...textBlock(0, ['Continued.']),
        ...messageEnd('end_turn'),
      ]),
    ]);
    providersFile(h, {'claude': _entry(up, models: _oneModel)});
    final core = await h.core();

    await _ask(core, 'read a.txt');
    core.send({'type': 'model', 'provider': 'claude', 'model': 'claude-a'});

    expect(await _ask(core, 'next'), 'Continued.');
    final messages = (up.calls.single.body as Map)['messages'] as List;
    expect(messages.map((m) => (m as Map)['role']), ['user', 'assistant', 'user', 'assistant', 'user']);
    expect(jsonEncode(messages), isNot(contains('Let me look')));
    expect(jsonEncode(messages), isNot(contains('"thinking"')));
  });
}
