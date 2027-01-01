import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Lua that waits for a process that never ends, as a provider or a recall does, and fails when it is
/// killed. `waiting` shows as a status item once the process runs.
final hang =
    '''
  local function hang()
    local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "hang.dart" }, lines = true })
    local event = p:read()
    if not event.exit then den.ui.status("hang", "waiting") end
    while not event.exit do event = p:read() end
    error("the process exited with code " .. event.exit, 0)
  end
''';

/// Answers with the messages it got, as JSON; `where` names the purpose or the prompt that hangs.
String provider(String where) =>
    '''
  $hang
  den.provider({ name = "slow", context_window = 1000, stream = function(request, emit)
    den.fs.write("asked-" .. #den.fs.list(".") .. ".txt", request.purpose)
    local last = request.messages[#request.messages].content[1].text
    if $where then
      emit({ type = "thinking", text = "Hm." })
      emit({ type = "text", text = "Half an " })
      emit({ type = "text", text = "answer" })
      emit({ type = "tool_call", id = "t1", name = "read", input = { path = "a.txt" } })
      hang()
    end
    emit({ type = "text", text = den.json.encode(request.messages) })
    emit({ type = "usage", input = 900, output = 1 })
  end })
''';

Harness _harness() => Harness.create(context: false)
  ..file('hang.dart', r'''
      import 'dart:io';
      void main() {
        File('pid.txt').writeAsStringSync('$pid');
        print('up');
        stdin.readLineSync();
      }
    ''');

Future<List<Map<String, Object?>>> _prompt(Core core, String text, {bool cancel = false}) async {
  final seen = <Map<String, Object?>>[];
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    if (cancel && m['type'] == 'status' && m['text'] == 'waiting') core.send({'type': 'cancel'});
    return m['type'] == 'turn_end';
  });
  core.send({'type': 'prompt', 'text': text});
  await done;
  return seen;
}

List<Object?> _errors(List<Map<String, Object?>> seen) => [
  for (final m in seen)
    if (m['type'] == 'error') m['message'],
];

/// The purposes of the provider calls so far.
List<String> _asked(Harness h) => [
  for (final f in Directory(h.workDir).listSync().whereType<File>().toList()..sort((a, b) => a.path.compareTo(b.path)))
    if (f.path.contains('asked-')) f.readAsStringSync(),
];

Map<String, Object?> _message(String role, String text) => {
  'role': role,
  'content': [
    {'type': 'text', 'text': text},
  ],
};

void main() {
  test('a cancel during a provider stream keeps the partial text only', () async {
    final h = _harness();
    final ext = h.extension('slow', provider('last == "one"'), capabilities: ['proc', 'fs']);
    final core = await h.core(extensions: [ext], provider: 'slow');

    final seen = await _prompt(core, 'one', cancel: true);

    expect(seen.where((m) => m['type'] == 'error'), [
      {'type': 'error', 'message': 'cancelled', 'ends_turn': true},
    ]);
    expect(h.entries.singleWhere((e) => e['type'] == 'error')['data'], {'message': 'cancelled', 'ends_turn': true});
    expect(seen.last, {'type': 'turn_end', 'text': 'Half an answer'});
    final reply = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(reply['text'], 'Half an answer');
    expect(reply, isNot(contains('thinking')));
    expect(h.entries.where((e) => e['type'] == 'tool_call'), isEmpty);

    final next = await _prompt(core, 'two');
    expect(jsonDecode(next.last['text'] as String), [
      _message('user', 'one'),
      _message('assistant', 'Half an answer'),
      _message('user', 'two'),
    ]);
  });

  test('a cancel while a process starts kills it too', () async {
    final h = _harness()
      ..script([
        {
          'tool_calls': [
            {'id': 'c1', 'name': 'late', 'input': <String, Object?>{}},
          ],
        },
      ]);
    // The cancel arrives before the process has an id.
    final ext = h.extension(
      'late',
      '''
      $hang
      den.tool({ name = "late", run = function()
        den.ui.status("late", "starting")
        hang()
      end })
    ''',
      capabilities: ['proc'],
    );
    final core = await h.core(extensions: [ext]);
    final done = core.messages.firstWhere((m) {
      if (m['id'] == 'late') core.send({'type': 'cancel'});
      return m['type'] == 'turn_end';
    });
    core.send({'type': 'prompt', 'text': 'go'});
    await done;

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], startsWith('the process exited with code'));
  });

  test('a cancel spares the process that a stop handler of the turn before started', () async {
    final h = _harness()
      ..file('wait.dart', '''
        import 'dart:io';
        void main() {
          while (!File('cancelled.txt').existsSync()) {
            sleep(const Duration(milliseconds: 5));
          }
        }
      ''');
    final after = h.extension(
      'after',
      '''
      den.on("stop", function(turn)
        if turn.text == "Half an answer" then return end
        local p = den.proc.spawn({ cmd = ${jsonEncode(Platform.resolvedExecutable)}, args = { "wait.dart" } })
        local event
        repeat event = p:read() until event.exit
        den.ui.status("after", tostring(event.killed))
      end)
    ''',
      capabilities: ['proc'],
    );
    final ext = h.extension('slow', provider('last == "two"'), capabilities: ['proc', 'fs']);
    final core = await h.core(extensions: [after, ext], provider: 'slow');
    final killed = core.messages.firstWhere((m) => m['type'] == 'status' && m['id'] == 'after');
    final first = _prompt(core, 'one');
    final second = core.messages.where((m) => m['type'] == 'turn_end').take(2).last;
    core.send({'type': 'prompt', 'text': 'two'});
    core.messages.firstWhere((m) => m['type'] == 'status' && m['text'] == 'waiting').then((_) {
      core.send({'type': 'cancel'});
    });
    await first;
    await second;
    h.file('cancelled.txt', '');

    expect((await killed)['text'], 'false');
  });

  test('a cancel reaches a process of a turn that a stop handler started', () async {
    final h = _harness();
    final ext = h.extension(
      'again',
      '''
      ${provider('last == "again"')}
      local sent = false
      den.on("stop", function()
        if sent then return end
        sent = true
        den.prompt("again")
      end)
    ''',
      capabilities: ['proc', 'fs', 'prompt'],
    );
    final core = await h.core(provider: 'slow', extensions: [ext]);
    final seen = <Map<String, Object?>>[];
    var turns = 0;
    final done = core.messages.firstWhere((m) {
      seen.add(m);
      if (m['type'] == 'status' && m['text'] == 'waiting') core.send({'type': 'cancel'});
      return m['type'] == 'turn_end' && ++turns == 2;
    });

    core.send({'type': 'prompt', 'text': 'first'});

    await done.timeout(const Duration(seconds: 20));
    expect(_errors(seen), ['cancelled']);
  });

  test('a cancel during before_turn never asks the provider', () async {
    final h = _harness();
    final recall = h.extension(
      'recall',
      '''
      $hang
      den.on("before_turn", function(turn) if turn.prompt == "one" then hang() end end)
    ''',
      capabilities: ['proc'],
    );
    final ext = h.extension('slow', provider('false'), capabilities: ['proc', 'fs']);
    final core = await h.core(extensions: [recall, ext], provider: 'slow');

    final seen = await _prompt(core, 'one', cancel: true);

    expect(_errors(seen).last, 'cancelled');
    expect(_asked(h), isEmpty);
    expect(h.entries.where((e) => e['type'] == 'assistant'), isEmpty);
    final next = await _prompt(core, 'two');
    expect(jsonDecode(next.last['text'] as String), [_message('user', 'one'), _message('user', 'two')]);
  });

  test('a cancel during the auto-compaction is no failed compaction, and the turn ends', () async {
    final h = _harness();
    final ext = h.extension(
      'slow',
      provider('request.purpose == "compact" and #request.messages == 3'),
      capabilities: ['proc', 'fs'],
    );
    final core = await h.core(extensions: [ext], provider: 'slow');
    await _prompt(core, 'one');

    final seen = await _prompt(core, 'two', cancel: true);

    expect(_errors(seen), ['cancelled']);
    expect(_asked(h), ['turn', 'compact']);
    expect(h.entries.where((e) => e['type'] == 'compact'), isEmpty);
    // The session goes on: the next turn compacts first.
    final next = await _prompt(core, 'three');
    expect(_errors(next), isEmpty);
    expect(next.where((m) => m['type'] == 'compact'), hasLength(1));
  });

  test('a signal ends den -p: the turn is cancelled and logged, and nothing is printed as the answer', () async {
    final h = _harness();
    final ext = h.extension('slow', provider('true'), capabilities: ['proc', 'fs']);
    final signals = StreamController<ProcessSignal>.broadcast();
    addTearDown(signals.close);
    final out = StringBuffer();

    final code = await runCli(
      ['--data-dir', h.dataDir, '--cwd', h.workDir, '-e', ext, '--provider', 'slow', '-p', 'one'],
      env: h.env,
      out: out,
      err: _Watched((text) {
        if (text.contains('waiting')) signals.add(ProcessSignal.sighup);
      }),
      watchSignal: (signal) => signals.stream.where((s) => s == signal),
    );

    expect((code, '$out'), (129, ''));
    expect(signals.hasListener, isFalse);
    final reply = h.entries.singleWhere((e) => e['type'] == 'assistant')['data'] as Map;
    expect(reply['text'], 'Half an answer');
    expect(_asked(h), ['turn']);
  });

  test('den gives up on slow stop work after a signal, but still kills its processes', () async {
    final h = _harness()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension(
      'slow',
      '''
      $hang
      den.on("stop", hang)
      den.on("shutdown", function(e) den.fs.write("ended.txt", e.reason) end)
    ''',
      capabilities: ['proc', 'fs'],
    );
    final core = await h.core(extensions: [ext]);
    final waiting = core.messages.firstWhere((m) => m['text'] == 'waiting');
    await _prompt(core, 'go');
    await waiting;

    await core.terminate(limit: Duration.zero);

    expect(File('${h.workDir}/ended.txt').readAsStringSync(), 'signal');
    expect(Process.killPid(int.parse(File('${h.workDir}/pid.txt').readAsStringSync())), isFalse);
  });
}

/// A sink that hands each text to [onWrite].
class _Watched extends StringBuffer {
  final void Function(String text) onWrite;
  _Watched(this.onWrite);

  @override
  void writeln([Object? text = '']) {
    super.writeln(text);
    onWrite('$text');
  }
}
