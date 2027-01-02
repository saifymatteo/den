import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'support/acp_client.dart';
import 'support/harness.dart';

/// An error of den with [code] and a message with [text].
Matcher _error(int code, String text) =>
    throwsA(isA<AcpError>().having((e) => e.code, 'code', code).having((e) => e.message, 'message', contains(text)));

/// A reply that starts a command which runs until something ends it. [seconds] marks its process.
Map<String, Object?> _slowCommand(String seconds) => {
  'text': 'Wait.',
  'tool_calls': [
    {
      'id': 't1',
      'name': 'bash',
      'input': {'command': 'sleep $seconds'},
    },
  ],
};

/// Whether a process with [text] in its command line runs.
Future<bool> _runs(String text) async => '${(await Process.run('ps', ['-A', '-o', 'args='])).stdout}'.contains(text);

Future<void> _until(Future<bool> Function() holds) async {
  while (!await holds()) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  late Harness h;
  setUp(() => h = Harness.create());

  test('den says which version it speaks and what it can do', () async {
    final editor = AcpClient.start(h);

    final answer = await editor.initialize();

    expect(answer['protocolVersion'], 1);
    expect(answer['agentInfo'], containsPair('name', 'den'));
    expect((answer['agentCapabilities']! as Map)['sessionCapabilities'], {'close': <String, Object?>{}});
    expect(answer['authMethods'], isEmpty);
    expect(await editor.end(), 0);
  });

  test('a prompt gets its thinking and its reply in parts, apart from each other', () async {
    h.script([
      {'thinking': 'Say hello.', 'text': 'Hello from den.'},
    ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);

    expect(await editor.prompt(chat, 'hi'), 'end_turn');

    expect(editor.chunks(chat, 'agent_thought_chunk'), ['Say hello.']);
    expect(editor.chunks(chat, 'agent_message_chunk'), ['Hello ', 'from ', 'den.']);
  });

  test('a chat works in the folder that the editor names, with its AGENTS.md and extensions', () async {
    h.file('AGENTS.md', 'Use tabs.');
    final sees = h.extension('sees', '''
      den.on("session_start", function(e) den.ui.status("start", tostring(e.interactive) .. tostring(e.terminal)) end)
      den.provider({ name = "sees", context_window = 1000, stream = function(request, emit)
        local rule = request.system:find("Use tabs.", 1, true) and "rule" or "no rule"
        emit({ type = "text", text = den.cwd() .. "|" .. rule .. "|" .. request.messages[1].content[1].text })
      end })
    ''');
    final editor = await AcpClient.ready(h, args: ['-e', sees, '--provider', 'sees']);
    final chat = await editor.open(h.workDir);

    await editor.request('session/prompt', {
      'sessionId': chat,
      'prompt': [
        {'type': 'text', 'text': 'look at'},
        {'type': 'resource_link', 'name': 'a b.txt', 'uri': '${Uri.file('${h.workDir}/a b.txt')}'},
      ],
    });

    final [folder, rule, ...prompt] = editor.chunks(chat, 'agent_message_chunk').join().split('|');
    expect(folder, h.workDir);
    expect(rule, 'rule');
    expect(prompt.join(), allOf(contains('look at\n\n'), contains('a b.txt')));
  });

  test('a tool call shows its name and its state', () async {
    h
      ..file('a.txt', 'one')
      ..script([
        {
          'tool_calls': [
            {
              'id': 't1',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
            {
              'id': 't2',
              'name': 'read',
              'input': {'path': 'none.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);

    await editor.prompt(chat, 'read');

    final calls = editor.updatesOf(chat, 'tool_call');
    expect(
      [for (final call in calls) (call['toolCallId'], call['title'], call['status'])],
      [('t1', 'read', 'in_progress'), ('t2', 'read', 'in_progress')],
    );
    final results = editor.updatesOf(chat, 'tool_call_update');
    expect([for (final call in results) (call['toolCallId'], call['status'])], [('t1', 'completed'), ('t2', 'failed')]);
  });

  test('a stop ends the turn and its command, and the next prompt works', () async {
    h.script([
      _slowCommand('600'),
      {'text': 'Back.'},
    ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);
    final started = editor.nextUpdate('tool_call');
    final stopped = editor.prompt(chat, 'wait');
    await started;

    editor.notify('session/cancel', {'sessionId': chat});

    expect(await stopped, 'cancelled');
    expect(editor.updatesOf(chat, 'tool_call_update').single['status'], 'failed');
    expect(await editor.prompt(chat, 'again'), 'end_turn');
  });

  test('a stop right after a prompt stops that prompt and no later one', () async {
    h.script([
      {'text': 'Yes.'},
    ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);

    final first = editor.prompt(chat, 'no');
    editor.notify('session/cancel', {'sessionId': chat});
    final second = editor.prompt(chat, 'yes');

    expect(await Future.wait([first, second]), ['cancelled', 'end_turn']);
  });

  test('a prompt during a turn that den started joins it, and its answer comes at the end', () async {
    final starts = h.extension(
      'starts',
      '''
      den.on("session_start", function() den.prompt("from the extension") end)
      den.provider({ name = "starts", context_window = 1000, stream = function(request, emit)
        emit({ type = "text", text = "Saw " .. #request.messages })
        while #request.messages == 1 and not pcall(den.fs.read, den.cwd() .. "/go") do den.sleep(20) end
      end })
    ''',
      capabilities: ['fs', 'prompt'],
    );
    final editor = await AcpClient.ready(h, args: ['-e', starts, '--provider', 'starts']);
    final begun = editor.nextUpdate('agent_message_chunk');
    final chat = await editor.open(h.workDir);
    await begun;

    final answer = editor.prompt(chat, 'mine');
    h.file('go', '');

    expect(await answer, 'end_turn');
    expect(editor.chunks(chat, 'agent_message_chunk'), ['Saw 1', 'Saw 3']);
  });

  test('two chats run a turn at the same time', () async {
    // Each reply waits for the other one to start.
    final meets = h.extension(
      'meets',
      '''
      den.provider({ name = "meets", context_window = 1000, stream = function(request, emit)
        local name = request.messages[1].content[1].text:match("^%a+")
        local other = name == "left" and "right" or "left"
        den.fs.write(den.cwd() .. "/" .. name, "")
        while not pcall(den.fs.read, den.cwd() .. "/" .. other) do den.sleep(20) end
        emit({ type = "text", text = name })
      end })
    ''',
      capabilities: ['fs'],
    );
    final editor = await AcpClient.ready(h, args: ['-e', meets, '--provider', 'meets']);
    final [left, right] = await Future.wait([editor.open(h.workDir), editor.open(h.workDir)]);

    expect(await Future.wait([editor.prompt(left, 'left'), editor.prompt(right, 'right')]), ['end_turn', 'end_turn']);

    expect(editor.chunks(left, 'agent_message_chunk'), ['left']);
    expect(editor.chunks(right, 'agent_message_chunk'), ['right']);
  });

  test('a closed chat ends its turn and is gone, and the others go on', () async {
    h.script([_slowCommand('600')]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);
    final other = await editor.open(h.workDir);
    final started = editor.nextUpdate('tool_call');
    final stopped = editor.prompt(chat, 'wait');
    await started;

    await editor.request('session/close', {'sessionId': chat});

    expect(await stopped, 'cancelled');
    await expectLater(editor.prompt(chat, 'x'), _error(-32002, chat));
    // Closing it again is no error.
    await editor.request('session/close', {'sessionId': chat});
    h.script([
      {'text': 'Here.'},
    ]);
    expect(await editor.prompt(other, 'x'), 'end_turn');
  });

  for (final reason in ['max_tokens', 'refusal']) {
    test('a reply that stops by $reason says so', () async {
      h.script([
        {'text': 'Cut', 'stop': reason},
      ]);
      final editor = await AcpClient.ready(h);

      expect(await editor.prompt(await editor.open(h.workDir), 'x'), reason);
    });
  }

  test('a turn that starts before the chat is open loses no text and answers no other prompt', () async {
    final starts = h.extension(
      'starts',
      '''
      den.on("session_start", function() den.prompt("early") end)
      den.provider({ name = "starts", context_window = 1000, stream = function(request, emit)
        emit({ type = "text", text = "Saw " .. request.messages[#request.messages].content[1].text:match("%a+") })
      end })
    ''',
      capabilities: ['prompt'],
    );
    final slow = h.extension('slow', 'den.on("session_start", function() den.sleep(300) end)');
    final editor = await AcpClient.ready(h, args: ['-e', starts, '-e', slow, '--provider', 'starts']);
    final chat = await editor.open(h.workDir);

    expect(await editor.prompt(chat, 'mine'), 'end_turn');

    expect(editor.chunks(chat, 'agent_message_chunk'), ['Saw early', 'Saw mine']);
  });

  test('an image that an extension shows is its text and its path, without control characters', () async {
    final picture = img.encodePng(img.Image(width: 3, height: 2));
    final odd = Platform.isWindows ? 'b.png' : 'b\x1b[31m\n.png';
    for (final name in ['a.png', odd]) {
      File('${h.workDir}/$name').writeAsBytesSync(picture);
    }
    final shows = h.extension(
      'shows',
      '''
      den.provider({ name = "shows", context_window = 1000, stream = function(_, emit)
        emit({ type = "text", text = "Look." })
        den.ui.image("a.png", "The menu")
        den.ui.image(${jsonEncode(odd).replaceAll(r'\u001b', r'\x1b')})
        emit({ type = "text", text = "Good?" })
      end })
    ''',
      capabilities: ['fs'],
    );
    final editor = await AcpClient.ready(h, args: ['-e', shows, '--provider', 'shows']);
    final chat = await editor.open(h.workDir);

    await editor.prompt(chat, 'hi');

    final dir = '${h.workDir}${Platform.pathSeparator}';
    final clean = odd.replaceAll(RegExp(r'[\x1b\n]'), ' ');
    expect(editor.chunks(chat, 'agent_message_chunk'), [
      'Look.',
      '\n\nThe menu: ${dir}a.png\n\n',
      '\n\n$dir$clean\n\n',
      'Good?',
    ]);
  });

  test('extensions know that an editor shows no forms', () async {
    final asks = h.extension('asks', '''
      den.provider({ name = "asks", context_window = 1000, stream = function(_, emit)
        local waits, background = den.ui.shows_forms(), den.ui.shows_forms({ background = true })
        emit({ type = "text", text = tostring(waits) .. " " .. tostring(background) })
      end })
    ''');
    final editor = await AcpClient.ready(h, args: ['-e', asks, '--provider', 'asks']);
    final chat = await editor.open(h.workDir);

    await editor.prompt(chat, 'hi');

    expect(editor.chunks(chat, 'agent_message_chunk').join(), 'false false');
  });

  test('a prompt of an extension that another one takes over does not answer the user', () async {
    final starts = h.extension(
      'starts',
      '''
      den.on("session_start", function() den.prompt("early") end)
      den.provider({ name = "starts", context_window = 1000, stream = function(request, emit)
        local text = request.messages[#request.messages].content[1].text
        if text:find("taken") then den.sleep(300) end
        emit({ type = "text", text = text:find("taken") and "theirs" or "mine" })
      end })
    ''',
      capabilities: ['prompt'],
    );
    final takes = h.extension('takes', '''
      den.on("prompt", function(e) if e.text == "early" then return { text = "taken", received = true } end end)
    ''');
    final editor = await AcpClient.ready(h, args: ['-e', starts, '-e', takes, '--provider', 'starts']);
    final begun = editor.nextUpdate('agent_message_chunk');
    final chat = await editor.open(h.workDir);

    expect(await editor.prompt(chat, 'my prompt'), 'end_turn');

    await begun;
    expect(editor.chunks(chat, 'agent_message_chunk'), ['theirs', 'mine']);
  });

  test('a failed turn gives its reason, and the chat goes on', () async {
    h.script([]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);

    await expectLater(editor.prompt(chat, 'x'), _error(-32603, 'the script has no reply 1'));

    h.script([
      {'text': 'Now.'},
    ]);
    expect(await editor.prompt(chat, 'x'), 'end_turn');
  });

  test('without a provider, a prompt says what to run in a terminal', () async {
    final editor = await AcpClient.ready(h, args: []);
    final chat = await editor.open(h.workDir);

    await expectLater(editor.prompt(chat, 'x'), _error(-32603, 'In a terminal, run `claude auth login`'));
  });

  test('a message of an extension that fails goes to stderr', () async {
    h.script([
      {'text': 'Fine.'},
    ]);
    final fails = h.extension('fails', 'den.on("before_turn", function() error("broken", 0) end)');
    final editor = await AcpClient.ready(h, args: ['-e', fails, '--provider', 'echo']);
    final chat = await editor.open(h.workDir);

    expect(await editor.prompt(chat, 'x'), 'end_turn');

    expect('${editor.errors}', contains('broken'));
  });

  test('a wrong message gets an error, and den goes on', () async {
    final editor = AcpClient.start(h);
    await expectLater(editor.open(h.workDir), _error(-32600, 'initialize'));
    await editor.initialize();

    await expectLater(editor.request('session/nope', {}), _error(-32601, 'session/nope'));
    await expectLater(editor.request('session/new', {}), _error(-32602, 'cwd'));
    await expectLater(editor.request('session/new', [1]), _error(-32602, 'params'));
    await expectLater(editor.open('relative'), _error(-32602, 'absolute'));
    await expectLater(editor.open('${h.workDir}/none'), _error(-32602, 'does not exist'));
    await expectLater(editor.prompt('none', 'x'), _error(-32002, 'none'));
    final chat = await editor.open(h.workDir);
    final image = {
      'sessionId': chat,
      'prompt': [
        {'type': 'image', 'data': '', 'mimeType': 'image/png'},
      ],
    };
    await expectLater(editor.request('session/prompt', image), _error(-32602, 'image'));

    editor
      ..notify('session/nope', {})
      ..sendLine('no json')
      ..sendLine('[]')
      ..sendLine('{"jsonrpc":"2.0","id":"x"}')
      ..sendLine('{"jsonrpc":"2.0","id":7,"result":{}}');
    await editor.open(h.workDir);
    expect(
      [for (final stray in editor.strays) (stray['id'], (stray['error']! as Map)['code'])],
      [(null, -32700), (null, -32600), ('x', -32600)],
    );
  });

  test('den acp refuses the flags of one session', () async {
    final (code, out, err) = await h.cli(['acp']);

    expect((code, out), (64, ''));
    expect(err, contains('--cwd'));
  });

  group('as a process', () {
    test('den ends although an extension hangs at the start of a chat', () async {
      final hangs = h.extension('hangs', 'den.on("session_start", function() den.sleep(60000) end)');
      final (editor, _) = await AcpClient.spawn(h, args: ['-e', hangs]);
      await editor.initialize();
      editor.open(h.workDir).ignore();

      expect(await editor.end().timeout(const Duration(seconds: 20)), 0);
    });

    test('print of an extension does not reach stdout', () async {
      final prints = h.extension('prints', 'print("loud", 1)');
      h.script([
        {'text': 'Fine.'},
      ]);
      final (editor, _) = await AcpClient.spawn(h, args: ['-e', prints]);
      await editor.initialize();

      expect(await editor.prompt(await editor.open(h.workDir), 'x'), 'end_turn');

      await editor.end();
      expect('${editor.errors}', contains('loud\t1'));
    });

    for (final (how, end) in <(String, void Function(AcpClient, Process))>[
      ('the editor ends', (editor, _) => unawaited(editor.end())),
      ('the editor crashes', (editor, _) => unawaited(editor.crash())),
      (
        'the editor ends while a chat closes',
        (editor, _) {
          editor.request('session/close', {'sessionId': editor.chats.single}).ignore();
          unawaited(editor.end());
        },
      ),
      ('a signal ends den', (_, process) => process.kill()),
    ]) {
      test('no process stays behind when $how', () async {
        // A time that no other process has.
        final seconds = '${600 + pid / 1e7}';
        addTearDown(() => Process.run('pkill', ['-9', '-f', 'sleep $seconds']));
        h.script([_slowCommand(seconds)]);
        final (editor, process) = await AcpClient.spawn(h);
        await editor.initialize();
        final chat = await editor.open(h.workDir);
        editor.prompt(chat, 'wait').ignore();
        await _until(() => _runs('sleep $seconds'));

        end(editor, process);

        expect(await editor.exitCode, 0, reason: '${editor.errors}');
        expect(await _runs('sleep $seconds'), isFalse);
      }, testOn: '!windows');
    }
  });
}
