import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  group('estimate', meterTable);

  test('the core sends a meter message with used and limit tokens after each provider reply', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
          'usage': {'input': 100, 'output': 20, 'cache_read': 1000, 'cache_write': 50},
        },
        {
          'text': 'Done.',
          'usage': {'input': 30, 'output': 5, 'cache_read': 1170},
        },
      ])
      ..file('a.txt', 'alpha');
    final core = await h.core();

    final seen = await prompt(core, 'read a.txt');

    final meters = seen.where((m) => m['type'] == 'meter').toList();
    expect(meters, [
      {'type': 'meter', 'used': 1170, 'limit': 200000},
      {'type': 'meter', 'used': 1205, 'limit': 200000},
    ]);
    // Each meter follows its reply: the first comes before the tool runs.
    expect(seen.indexOf(meters.first), lessThan(seen.indexWhere((m) => m['type'] == 'tool_result')));
  });
}

Entry _entry(String type, Map<String, Object?> data) => {'type': type, 'data': data};

void meterTable() {
  final reply = _entry(EntryType.assistant, {
    'text': 'Reading.',
    'usage': {'input': 10, 'output': 5, 'cache_read': 85},
  });
  final call = _entry(EntryType.toolCall, {
    'id': 'c1',
    'name': 'read',
    'input': {'path': 'a.txt'},
  });
  // 40 characters: 10 tokens.
  final result = _entry(EntryType.toolResult, {'id': 'c1', 'content': 'x' * 40, 'is_error': false});
  // 9 characters: 3 tokens (rounded up).
  final prompt = _entry(EntryType.user, {'text': 'next step'});

  final cases = <String, (List<Entry>, int)>{
    'a model entry between a reply and its calls does not count the calls twice': (
      [
        reply,
        _entry(EntryType.model, {'model': 'm'}),
        call,
      ],
      100,
    ),
    'no entries': ([], 0),
    'the reply usage alone': ([reply], 100),
    'entries after the reply add an estimate': ([reply, call, result, prompt], 113),
    'an older estimate is replaced by the next usage': (
      [
        prompt,
        reply,
        result,
        _entry(EntryType.assistant, {
          'text': '',
          'usage': {'input': 200},
        }),
      ],
      200,
    ),
    // Unmeasured reply text ('Reading.' = 2 tokens) and its call ('read{"path":"a.txt"}' = 5 tokens) count.
    'without usage everything is estimated': (
      [
        prompt,
        _entry(EntryType.assistant, {'text': 'Reading.'}),
        call,
      ],
      10,
    ),
    // The summary message (38 prefix characters + 'S' * 40 = 20 tokens) replaces the range; the kept reply is estimated
    // ('Reading.' = 2). The first usage, 100, is 95 above the estimate of its prompt and reply: the system prompt and
    // the tools, which stay. The prompt after the compact entry adds 3.
    'a compact entry resets used to the summary plus the kept entries': (
      [
        {'id': 'p', 'parent': null, ...prompt},
        {'id': 'r1', 'parent': 'p', ...reply},
        {'id': 'r2', 'parent': 'r1', ...reply},
        {
          'id': 'c',
          'parent': 'r2',
          ..._entry(EntryType.compact, {'from': 'p', 'to': 'r1', 'summary': 'S' * 40}),
        },
        {'id': 'p2', 'parent': 'c', ...prompt},
      ],
      120,
    ),
    // 10 fixed tokens; then the usage is twice the estimate (410 for 200), so the kept 100 count as 200, the summary's 20 as 40.
    'the usage before a compaction corrects the estimate after it': (
      [
        {
          'id': 'a',
          'parent': null,
          ..._entry(EntryType.assistant, {
            'text': '',
            'usage': {'input': 10},
          }),
        },
        {
          'id': 'p',
          'parent': 'a',
          ..._entry(EntryType.user, {'text': 'x' * 400}),
        },
        {
          'id': 'q',
          'parent': 'p',
          ..._entry(EntryType.user, {'text': 'x' * 400}),
        },
        {
          'id': 'b',
          'parent': 'q',
          ..._entry(EntryType.assistant, {
            'text': '',
            'usage': {'input': 410},
          }),
        },
        {
          'id': 'c',
          'parent': 'b',
          ..._entry(EntryType.compact, {'from': 'a', 'to': 'p', 'summary': 'S' * 40}),
        },
      ],
      250,
    ),
    'session_start and error do not count': (
      [
        _entry(EntryType.sessionStart, {'cwd': '/x'}),
        _entry(EntryType.error, {'message': 'boom'}),
      ],
      0,
    ),
  };
  for (final MapEntry(key: name, value: (entries, used)) in cases.entries) {
    test('meter: $name', () => expect(meter(entries, 1000), {'used': used, 'limit': 1000}));
  }
}
