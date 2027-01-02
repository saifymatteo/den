import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// A provider that works in one long turn: it calls the tool `work` in each reply but the last. [used] has the
/// tokens in use after each reply; the context holds 1000, so den compacts at 800. It shows each request as the
/// status `turn` or `compact`.
String _worker(List<int> used) =>
    '''
  local used, n = { ${used.join(', ')} }, 0
  den.tool({ name = "work", description = "Works.", run = function() return "worked " .. n end })
  den.provider({ name = "worker", context_window = 1000, stream = function(request, emit)
    den.ui.status(request.purpose, den.json.encode(request.messages))
    if request.purpose == "compact" then return emit({ type = "text", text = "by the model" }) end
    n = n + 1
    emit({ type = "text", text = "reply " .. n })
    if n < #used then emit({ type = "tool_call", id = "call_1", name = "work" }) end
    emit({ type = "usage", input = used[n] })
  end })
''';

typedef _Run = ({Harness h, Core core, List<Map<String, Object?>> seen});

Future<_Run> _start(List<int> used, String extension) async {
  final h = Harness.create(context: false);
  final core = await h.core(
    extensions: [h.extension('worker', _worker(used)), h.extension('own', extension)],
    provider: 'worker',
  );
  final seen = <Map<String, Object?>>[];
  core.messages.listen(seen.add);
  return (h: h, core: core, seen: seen);
}

extension on _Run {
  /// The messages of each request with [purpose], in short: `role:text`.
  List<List<String>> requests(String purpose) => [
    for (final m in seen)
      if (m['type'] == 'status' && m['id'] == purpose)
        [
          for (final message in (jsonDecode('${m['text']}') as List).cast<Map>())
            '${message['role']}:${[for (final b in message['content'] as List) b['text'] ?? b['content'] ?? b['name']].join('|')}',
        ],
  ];

  List<Object?> get errors => [
    for (final m in seen)
      if (m['type'] == 'error') m['message'],
  ];

  List<Map> get compactions => [
    for (final e in h.entries)
      if (e['type'] == 'compact') e['data'] as Map,
  ];
}

void main() {
  test('a handler compacts inside a long turn without the model, and the turn goes on', () async {
    final run = await _start(
      [100, 850, 300],
      '''
      den.on("before_compact", function(e) return { summary = "mine", keep = #e.messages - 1 } end)
      den.on("compact", function(e) return e.summary .. " of " .. #e.messages end)
    ''',
    );
    await prompt(run.core, 'go');

    expect(run.errors, isEmpty);
    expect(run.requests('compact'), isEmpty);
    expect(run.requests('turn').last, ['user:${summaryPrefix}mine of 3', 'assistant:reply 2|work', 'tool:worked 2']);
  });

  test('clients learn when a compaction starts inside a turn, and when it ends', () async {
    final run = await _start(
      [100, 850, 850, 300],
      '''
      local n = 0
      den.on("before_compact", function(e)
        n = n + 1
        if n == 1 then return false end
        return { summary = "mine", keep = #e.messages - 1 }
      end)
    ''',
    );
    await prompt(run.core, 'go');
    final shown = [
      for (final m in run.seen)
        if (m['type'] == 'work') '${m['kind'] ?? 'no'} work' else if (m['type'] == 'compact') 'compacted',
    ];
    expect(shown, ['compact work', 'compacted', 'no work'], reason: 'the handler postpones the first time');
  });

  test('clients learn of a compaction that no handler can postpone before the handlers run', () async {
    final run = await _start(
      [100, 100, 960, 300],
      '''
      den.on("before_compact", function(e)
        den.ui.status("asked", "yes")
        return false
      end)
    ''',
    );
    List<String> shown() => [
      for (final m in run.seen)
        if (m['type'] == 'work') '${m['kind'] ?? 'no'} work' else if (m['id'] == 'asked') 'asked',
    ];
    await prompt(run.core, 'go');
    // The context is nearly full after the third reply.
    expect(shown(), ['compact work', 'asked', 'no work']);

    run.seen.clear();
    final end = run.core.messages.firstWhere((m) => m['type'] == 'command_end');
    run.core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await end;
    expect(shown(), ['compact work', 'asked', 'no work']);
  });

  test('keep can leave nothing but the summary, and the next compaction by the model takes all', () async {
    final run = await _start(
      [850, 850, 300],
      '''
      local done = false
      den.on("before_compact", function(e)
        if done then return end
        done = true
        return { summary = "mine", keep = #e.messages + 1 }
      end)
    ''',
    );
    await prompt(run.core, 'go');

    expect(run.errors, isEmpty);
    expect(run.requests('turn'), [
      ['user:go'],
      ['user:${summaryPrefix}mine'],
      ['user:${summaryPrefix}by the model'],
    ]);
  });

  test('a keep that would leave a result without its call is an error, and den cuts as always', () async {
    final run = await _start([
      100,
      300,
    ], 'den.on("before_compact", function() return { summary = "mine", keep = 3 } end)');
    await prompt(run.core, 'go');
    await prompt(run.core, 'more');
    final end = run.core.messages.firstWhere((m) => m['type'] == 'command_end');
    run.core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await end;

    expect(run.errors, contains('before_compact: message 3 cannot be the first to keep'));
    expect(deriveHistory(run.h.entries).first['content'], [
      {'type': 'text', 'text': '${summaryPrefix}mine'},
    ]);
    expect(deriveHistory(run.h.entries)[1]['role'], 'user');
  });

  test('a failed handler leaves the compaction to the model', () async {
    final run = await _start([100, 100], 'den.on("before_compact", function() error("no") end)');
    await prompt(run.core, 'go');
    await prompt(run.core, 'more');
    final end = run.core.messages.firstWhere((m) => m['type'] == 'command_end');
    run.core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await end;

    expect(run.compactions.single['summary'], 'by the model');
  });

  test('false waits for the next reply, but not when the context is nearly full', () async {
    final run = await _start(
      [100, 850, 960, 300],
      '''
      den.on("before_compact", function(e)
        den.ui.status("asked", tostring(e.used >= 950))
        return false
      end)
    ''',
    );
    await prompt(run.core, 'before');
    final asked = [
      for (final m in run.seen)
        if (m['type'] == 'status' && m['id'] == 'asked') m['text'],
    ];

    expect(asked, ['false', 'true']);
    // The turn is the first one, so nothing came before its prompt: den had nothing to compact.
    expect(run.compactions, isEmpty);
    expect(run.errors, isEmpty);
  });

  test('den does not compact on its own when the size of the context is not known', () async {
    final h = Harness.create();
    final ext = h.extension('blind', '''
      den.on("before_compact", function() den.ui.status("asked", "yes") end)
      den.provider({ name = "blind", stream = function(_, emit) emit({ type = "text", text = "ok" }) end })
    ''');
    final core = await h.core(extensions: [ext], provider: 'blind');
    await prompt(core, 'one');
    final seen = await prompt(core, 'two');

    expect(seen.where((m) => m['id'] == 'asked'), isEmpty);
    expect(h.entries.where((e) => e['type'] == 'compact'), isEmpty);
  });

  test('false does not stop /compact', () async {
    final run = await _start([100, 100], 'den.on("before_compact", function() return false end)');
    await prompt(run.core, 'go');
    await prompt(run.core, 'more');
    final end = run.core.messages.firstWhere((m) => m['type'] == 'command_end');
    run.core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await end;

    expect(run.compactions, hasLength(1));
  });

  test('before_reply gives the model a text inside the turn, once', () async {
    final run = await _start(
      [100, 750, 760, 300],
      '''
      den.on("before_reply", function(e)
        den.ui.status("limits", e.compact_at .. " of " .. e.limit)
        if e.used >= 700 and #e.sent == 0 then return { message = "wrap up", label = "Nearly full" } end
      end)
    ''',
    );
    await prompt(run.core, 'go');

    expect(run.seen.firstWhere((m) => m['id'] == 'limits')['text'], '800 of 1000');
    expect(run.requests('turn')[1], hasLength(3));
    expect(run.requests('turn')[2].last, 'user:wrap up');
    expect(run.requests('turn')[3].where((m) => m == 'user:wrap up'), hasLength(1));
    // The user sees it, now and after a restart.
    expect(run.seen.where((m) => m['type'] == 'prompt').last, {
      'type': 'prompt',
      'text': 'wrap up',
      'label': 'Nearly full',
      'from': 'own',
      'steered': true,
    });
    final answer = run.core.messages.firstWhere((m) => m['type'] == 'session');
    run.core.send({'type': 'session'});
    final shown = ((await answer)['transcript'] as List).cast<Map>().where((e) => e['type'] == 'message');
    expect(shown.single['data'], {'extension': 'own', 'text': 'wrap up', 'label': 'Nearly full'});
  });
}
