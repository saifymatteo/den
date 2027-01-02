import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:den/den.dart';
import 'package:den/src/cli.dart' show resumeCommand;
import 'package:den/src/tui/program_status.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

const _token = 'dummy-token-replace-me';

/// Watches [core] the way the TUI does. Returns the status and the bodies of
/// the sequences it writes.
(ProgramStatus, List<String>) _watch(Core core, {String? token}) {
  final sequences = <String>[];
  final status = ProgramStatus(
    write: (data) {
      expect(data, allOf(startsWith('\x1b]'), endsWith('\x1b\\')));
      sequences.add(data.substring(2, data.length - 2));
    },
    info: core.info,
    resumeCommand: resumeCommand,
    pid: 42,
    token: token,
  );
  core.messages.listen(status.received);
  return (status, sequences);
}

/// Sends [message] to [core] as the TUI does and waits for the message [end].
Future<void> _send(Core core, ProgramStatus status, Map<String, Object?> message, String end) async {
  final done = core.messages.firstWhere((m) => m['type'] == end);
  status.sent(message);
  core.send(message);
  await done;
  await pumpEventQueue();
}

Map<String, String> _pairs(String body) => {
  for (final pair in body.substring(body.indexOf(';') + 1).split(':'))
    pair.substring(0, pair.indexOf('=')): pair.substring(pair.indexOf('=') + 1),
};

String _decode(String text) => utf8.decode(base64.decode(text));

/// `state` or `state: message` of each status report.
List<String> _states(List<String> sequences) => [
  for (final s in sequences)
    if (s.startsWith('7501;'))
      if (_pairs(s) case {'state': final state, 'msg': final msg}) '$state: ${_decode(msg)}' else _pairs(s)['state']!,
];

List<Map<String, String>> _resumes(List<String> sequences) => [
  for (final s in sequences)
    if (s.startsWith('7577;')) _pairs(s),
];

List<String> _argv(Map<String, String> report) => report['argv']!.split(',').map(_decode).toList();

void main() {
  test('reports idle, working during a turn, then done with the session name', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final core = await h.core();
    final (status, sequences) = _watch(core);

    await _send(core, status, {'type': 'command', 'name': 'name', 'args': 'fix the footer'}, 'command_end');
    await _send(core, status, {'type': 'prompt', 'text': 'secret prompt'}, 'turn_end');

    expect(_states(sequences), ['idle', 'working: fix the footer', 'done: fix the footer']);
    expect(sequences.where((s) => s.startsWith('7501;')), everyElement(contains(':app=den')));
    expect(sequences.where((s) => s.startsWith('2;')), ['2;den - work', '2;den - fix the footer - work']);
  });

  test('a failed turn reports the first line of its error', () async {
    final h = Harness.create()..script([]);
    final core = await h.core();
    final (status, sequences) = _watch(core);
    final error = core.messages.firstWhere((m) => m['type'] == 'error');

    await _send(core, status, {'type': 'prompt', 'text': 'hello'}, 'turn_end');

    final message = '${(await error)['message']}'.split('\n').first;
    expect(_states(sequences), ['idle', 'working', 'error: $message']);
  });

  test('a cancelled turn reports idle; a prompt that waits keeps den working', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);

    status
      ..sent({'type': 'prompt', 'text': 'one'})
      ..sent({'type': 'prompt', 'text': 'two'})
      ..received({'type': 'turn_end', 'text': 'ok'})
      ..sent({'type': 'cancel'})
      ..received({'type': 'error', 'message': 'cancelled'})
      ..received({'type': 'turn_end', 'text': null});

    expect(_states(sequences), ['idle', 'working', 'working', 'working', 'idle']);
  });

  test('a turn that the core cancelled, such as after a cancelled form, reports idle', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);

    status
      ..sent({'type': 'prompt', 'text': 'one'})
      ..sent({'type': 'form_answer', 'id': 'form-1', 'action': 'cancel'})
      ..received({'type': 'error', 'message': 'cancelled', 'ends_turn': true})
      ..received({'type': 'turn_end', 'text': ''});

    expect(_states(sequences), ['idle', 'working', 'idle']);
  });

  test('while a form is open, den waits for the user, whatever the turn does', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);
    Map<String, Object?> form(String id) => {
      'type': 'form',
      'id': id,
      'from': 'ask-user',
      'title': 'A private question',
    };

    status
      ..sent({'type': 'prompt', 'text': 'one'})
      ..received(form('form-1'))
      ..received(form('form-2'))
      ..received({'type': 'name', 'name': 'paint'})
      ..received({'type': 'form_closed', 'id': 'form-1'})
      ..received({'type': 'form_closed', 'id': 'form-2'})
      ..received(form('form-3'))
      ..received({'type': 'turn_end', 'text': 'ok'})
      ..received({'type': 'form_closed', 'id': 'form-3'});

    const waits = 'blocked: Waiting for your answer';
    expect(_states(sequences), ['idle', 'working', waits, 'working: paint', waits, 'idle']);
    expect(sequences.where((s) => s.contains('state=blocked')), everyElement(contains(':kind=question')));
  });

  test('a session that starts with an open form reports that den waits', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);

    status.received({
      'type': 'session',
      ...core.info,
      'forms': [
        {'id': 'form-1'},
      ],
    });
    expect(_states(sequences), ['idle', 'blocked: Waiting for your answer']);
    status.received({'type': 'session', ...core.info});
    expect(_states(sequences).last, 'idle');
  });

  test('a prompt that the user took back does not keep den working', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);

    status
      ..sent({'type': 'prompt', 'text': 'one'})
      ..sent({'type': 'prompt', 'text': 'two'})
      ..received({'type': 'taken_back', 'text': 'two'})
      ..received({'type': 'taken_back', 'text': null})
      ..received({'type': 'turn_end', 'text': 'ok'});

    expect(_states(sequences).last, startsWith('done'));
  });

  test('signs the resume command; /new replaces it and quit clears it', () async {
    final core = await Harness.create().core();
    final before = core.info['id'];
    final (status, sequences) = _watch(core, token: _token);

    await _send(core, status, {'type': 'command', 'name': 'new', 'args': ''}, 'command_end');
    status
      ..quit()
      ..received({'type': 'turn_end', 'text': 'late'});

    final [first, second, last] = _resumes(sequences);
    expect(_argv(first), ['den', '-r', before]);
    expect(_decode(first['cwd']!), core.info['cwd']);
    expect(first['pid'], '42');
    expect(_argv(second), ['den', '-r', core.info['id']]);
    expect(last['clear'], '1');
    for (final s in sequences.where((s) => s.startsWith('7577;'))) {
      final [body, mac] = s.substring('7577;'.length).split(':mac=');
      expect(mac, '${sha256.convert(utf8.encode('$body:$_token'))}');
      expect(s, isNot(contains(_token)));
    }
    expect(_states(sequences).last, 'clear', reason: 'nothing follows a quit');
  });

  test('without a token there is no resume report', () async {
    final (_, sequences) = _watch(await Harness.create().core());
    expect(_resumes(sequences), isEmpty);
  });

  test('a control character in the name cannot end the sequence', () async {
    final core = await Harness.create().core();
    final (status, sequences) = _watch(core);

    status.received({'type': 'name', 'name': 'a\x1b]0;x\x07b\nc'});

    expect(sequences.last, '2;den - a]0;xb - work');
  });

  test('the resume command keeps the data dir and the extension flags', () {
    final data = Directory('data').absolute.path;
    final ext = Directory('ext').absolute.path;
    expect(resumeCommand('id', dataDir: 'data', extensions: ['ext'], disabled: ['redact']), [
      'den', '--data-dir', data, '-e', ext, '--disable', 'redact', '-r', 'id', //
    ]);
  });

  test('a turn that an extension starts reports working, then done', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ask = h.extension('ask', 'den.command("ask", function() den.prompt("hello") end)', capabilities: ['prompt']);
    final core = await h.core(extensions: [ask]);
    final (status, sequences) = _watch(core);

    await _send(core, status, {'type': 'command', 'name': 'ask'}, 'turn_end');

    expect(_states(sequences), ['idle', 'working', 'done']);
  });

  test('a prompt that joins the running turn does not leave the state at working', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {'id': 's1', 'name': 'slow', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
      ]);
    final slow = h.extension(
      'slow',
      'den.tool({ name = "slow", parameters = { type = "object" }, run = function() den.sleep(200) return "ok" end })',
    );
    final core = await h.core(extensions: [slow]);
    final (status, sequences) = _watch(core);

    final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
    final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    for (final text in ['start', 'and this']) {
      status.sent({'type': 'prompt', 'text': text});
      core.send({'type': 'prompt', 'text': text});
      if (text == 'start') await running;
    }
    await done;
    await pumpEventQueue();

    expect(_states(sequences).last, 'done');
  });

  test('a message that an extension received counts once, as its own turn or in a running one', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
        {
          'tool_calls': [
            {'id': 's1', 'name': 'slow', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
      ]);
    final mail = h.extension('mail', '''
den.on("prompt", function(event)
  if event.text:match("^mail") then return { text = event.text .. "!", received = true } end
end)
den.tool({ name = "slow", parameters = { type = "object" }, run = function() den.sleep(200) return "ok" end })
''');
    final core = await h.core(extensions: [mail]);
    final (status, sequences) = _watch(core);
    final prompts = <Map<String, Object?>>[];
    core.messages.where((m) => m['type'] == 'prompt').listen(prompts.add);

    await _send(core, status, {'type': 'prompt', 'text': 'mail one'}, 'turn_end');
    expect(_states(sequences), ['idle', 'working', 'done']);

    final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
    final done = _send(core, status, {'type': 'prompt', 'text': 'start'}, 'turn_end');
    await running;
    status.sent({'type': 'prompt', 'text': 'mail two'});
    core.send({'type': 'prompt', 'text': 'mail two'});
    await done;

    expect(_states(sequences).last, 'done');
    expect([for (final p in prompts) (p['received'], p['steered'])], [(true, false), (null, false), (true, true)]);
  });
}
