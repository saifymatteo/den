import 'dart:convert';
import 'dart:io';

import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'support/acp_client.dart';
import 'support/harness.dart';

void main() {
  late Harness h;
  setUp(() => h = Harness.create());

  /// Lets the model make [calls] in a new chat, and returns the updates of each call in order.
  Future<List<List<Map<String, Object?>>>> run(
    List<(String, Object)> calls, {
    List<String> args = const ['--provider', 'echo'],
  }) async {
    h.script([
      {
        'tool_calls': [
          for (final (i, (name, input)) in calls.indexed) {'id': 't$i', 'name': name, 'input': input},
        ],
      },
      {'text': 'Done.'},
    ]);
    final editor = await AcpClient.ready(h, args: args);
    final chat = await editor.open(h.workDir);
    await editor.prompt(chat, 'go');
    return [
      for (final i in Iterable<int>.generate(calls.length))
        [
          for (final (_, update) in editor.updates)
            if (update['toolCallId'] == 't$i') update,
        ],
    ];
  }

  /// The path of a file in the working directory, as an editor gets it.
  String at(String name) => '${h.workDir}/$name'.replaceAll('/', Platform.pathSeparator);

  /// The texts in the content of [update].
  List<Object?> texts(Map<String, Object?> update) => [
    for (final part in update['content']! as List)
      if (part case {'type': 'content', 'content': {'type': 'text', 'text': final text}}) text,
  ];

  test('a call has a readable title and a kind, and a tool that den does not know has its name', () async {
    final own = h.extension('own', '''
      den.tool({ name = "deploy", description = "x", parameters = { type = "object" }, run = function() return "ok" end })
    ''');
    final calls = await run(
      [
        ('bash', {'command': 'echo one\necho two'}),
        ('read', {'path': 'a.txt'}),
        ('read', {'path': at('b.txt')}),
        ('read', {'path': '/skills/tdd/SKILL.md'}),
        (
          'edit',
          {
            'path': 'a.txt',
            'edits': [
              {'oldText': 'x', 'newText': 'y'},
            ],
          },
        ),
        ('write', {'path': 'c.txt', 'content': ''}),
        ('deploy', {'where': 'production'}),
      ],
      args: ['-e', own, '--provider', 'echo'],
    );

    expect(
      [for (final call in calls) (call.first['title'], call.first['kind'])],
      [
        ('echo one', 'execute'),
        ('read a.txt', 'read'),
        ('read b.txt', 'read'),
        ('skill tdd', 'read'),
        ('edit a.txt', 'edit'),
        ('write c.txt', 'edit'),
        ('deploy', 'other'),
      ],
    );
    expect([for (final call in calls) call.first['status']], everyElement('in_progress'));
    expect(calls.last.first['rawInput'], {'where': 'production'});
  });

  test('a call of a file tool leads to the file, and to the line that den knows', () async {
    h
      ..file('a.txt', 'one\r\ntwo\r\nthree\r\n')
      ..file('b.txt', 'one\ntwo\n');
    final calls = await run([
      ('read', {'path': 'a.txt'}),
      ('read', {'path': 'a.txt', 'offset': 2}),
      (
        'edit',
        {
          'path': './a.txt',
          'edits': [
            {'oldText': 'two\nthree', 'newText': 'four'},
          ],
        },
      ),
      ('write', {'path': 'b.txt', 'content': 'x'}),
      ('bash', {'command': 'echo'}),
    ]);

    expect(
      [for (final call in calls) call.first['locations']],
      [
        [
          {'path': at('a.txt')},
        ],
        [
          {'path': at('a.txt'), 'line': 2},
        ],
        [
          {'path': at('a.txt'), 'line': 2},
        ],
        [
          {'path': at('b.txt')},
        ],
        null,
      ],
    );
  });

  test('edit and write show what they change', () async {
    h
      ..file('a.txt', 'one\ntwo\n')
      ..file('old.txt', 'before\n');
    final calls = await run([
      (
        'edit',
        {
          'path': 'a.txt',
          'edits': [
            {'oldText': 'one', 'newText': '1'},
            {'oldText': 'two', 'newText': '2'},
          ],
        },
      ),
      ('write', {'path': 'old.txt', 'content': 'after\n'}),
      ('write', {'path': 'new.txt', 'content': 'hello\n'}),
    ]);

    expect(
      [for (final call in calls) call.first['content']],
      [
        [
          {'type': 'diff', 'path': at('a.txt'), 'oldText': 'one', 'newText': '1'},
          {'type': 'diff', 'path': at('a.txt'), 'oldText': 'two', 'newText': '2'},
        ],
        // Without its old text, an editor takes the file for a new one, and can delete it to undo the call.
        [
          {'type': 'diff', 'path': at('old.txt'), 'oldText': 'before\n', 'newText': 'after\n'},
        ],
        [
          {'type': 'diff', 'path': at('new.txt'), 'oldText': null, 'newText': 'hello\n'},
        ],
      ],
    );
    for (final call in calls) {
      expect(call.last, {'sessionUpdate': 'tool_call_update', 'toolCallId': anything, 'status': 'completed'});
    }
  });

  test('a write over a file that is no text shows no diff', () async {
    File(at('a.bin')).writeAsBytesSync([0xff, 0xfe, 0x00]);

    final [call] = await run([
      ('write', {'path': 'a.bin', 'content': 'text'}),
    ]);

    expect(call.first['content'], isNull);
    expect(call.last['status'], 'completed');
  });

  test('a path through a link names the file that changes', () async {
    Directory('${h.root.path}/other/in').createSync(recursive: true);
    Link(at('link')).createSync('${h.root.path}/other/in');
    h.file('b.txt', 'not this one');
    final other = File('${h.root.path}/other/b.txt')..writeAsStringSync('before');

    final [call] = await run([
      ('write', {'path': 'link/../b.txt', 'content': 'after'}),
    ]);

    expect(other.readAsStringSync(), 'after');
    expect(call.first['content'], [
      {'type': 'diff', 'path': other.resolveSymbolicLinksSync(), 'oldText': 'before', 'newText': 'after'},
    ]);
  }, testOn: '!windows');

  test('a write through a link to no file shows no diff: the link is not new', () async {
    Link(at('link.txt')).createSync(at('target.txt'));

    final [call] = await run([
      ('write', {'path': 'link.txt', 'content': 'x'}),
    ]);

    expect(call.first['content'], isNull);
  }, testOn: '!windows');

  test('the old text keeps its byte order mark', () async {
    File(at('a.txt')).writeAsBytesSync([0xef, 0xbb, 0xbf, 0x61]);

    final [call] = await run([
      ('write', {'path': 'a.txt', 'content': 'b'}),
    ]);

    expect(call.first['content'], [containsPair('oldText', '\u{feff}a')]);
  });

  test('a write before the chat is open shows the text from before it', () async {
    final starts = h.extension(
      'starts',
      'den.on("session_start", function() den.prompt("early") end)',
      capabilities: ['prompt'],
    );
    final slow = h.extension('slow', 'den.on("session_start", function() den.sleep(700) end)');
    h
      ..file('a.txt', 'before')
      ..script([
        {
          'tool_calls': [
            {
              'id': 't1',
              'name': 'write',
              'input': {'path': 'a.txt', 'content': 'after'},
            },
          ],
        },
        {'text': 'Done.'},
        {'text': 'Done.'},
      ]);
    final editor = await AcpClient.ready(h, args: ['-e', starts, '-e', slow, '--provider', 'echo']);
    final chat = await editor.open(h.workDir);
    await editor.prompt(chat, 'mine');

    expect(editor.updatesOf(chat, 'tool_call').single['content'], [containsPair('oldText', 'before')]);
  });

  test('a diff stays when the tool also gives output', () async {
    final own = h.extension('own', '''
      den.tool({ name = "write", description = "x", parameters = { type = "object" }, run = function(input, call)
        call.output("working")
        return "ok"
      end })
    ''');
    final [call] = await run(
      [
        ('write', {'path': 'a.txt', 'content': 'x'}),
      ],
      args: ['-e', own, '--disable', 'write', '--provider', 'echo'],
    );

    final diff = containsPair('type', 'diff');
    expect(call[1]['content'], [diff, containsPair('type', 'content')]);
    expect(call.last['content'], [diff]);
  });

  test('only a file tool leads to a file', () async {
    final own = h.extension('own', '''
      den.tool({ name = "get", description = "x", parameters = { type = "object" }, run = function() return "ok" end })
    ''');
    final [call] = await run(
      [
        ('get', {'path': 'https://example.com/a'}),
      ],
      args: ['-e', own, '--provider', 'echo'],
    );

    expect(call.first['title'], 'get https://example.com/a');
    expect(call.first['locations'], isNull);
  });

  test('a folder that ends with a separator gives clean paths', () async {
    h
      ..file('a.txt', 'one')
      ..script([
        {
          'tool_calls': [
            {
              'id': 't1',
              'name': 'read',
              'input': {'path': at('a.txt')},
            },
            {
              'id': 't2',
              'name': 'read',
              'input': {'path': 'a.txt'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open('${h.workDir}${Platform.pathSeparator}');
    await editor.prompt(chat, 'go');

    for (final call in editor.updatesOf(chat, 'tool_call')) {
      expect(call['title'], 'read a.txt');
      expect(call['locations'], [
        {'path': at('a.txt')},
      ]);
    }
  });

  test('a result shows its text: output as code, other text as it is', () async {
    h.file('a.md', 'A ```fence``` inside.');
    final own = h.extension('own', '''
      den.tool({ name = "report", description = "x", parameters = { type = "object" }, run = function() return "**Bold**" end })
    ''');
    final calls = await run(
      [
        ('bash', {'command': 'echo hello'}),
        ('read', {'path': 'a.md'}),
        ('report', {}),
        ('bash', {'command': 'true'}),
      ],
      args: ['-e', own, '--provider', 'echo'],
    );

    expect(
      [for (final call in calls.take(3)) texts(call.last)],
      [
        ['```\nhello\n[exit code 0]\n```'],
        ['````\nA ```fence``` inside.\n````'],
        ['**Bold**'],
      ],
    );
  });

  test('a failed and a blocked call show the reason', () async {
    final blocks = h.extension('blocks', '''
      den.on("tool_call", function(e) if e.name == "write" then return { block = "not here" } end end)
    ''');
    h.file('b.txt', 'keep');
    final calls = await run(
      [
        ('read', {'path': 'none.txt'}),
        ('write', {'path': 'b.txt', 'content': 'x'}),
      ],
      args: ['-e', blocks, '--provider', 'echo'],
    );

    expect([for (final call in calls) call.last['status']], ['failed', 'failed']);
    expect(texts(calls.first.last).single, contains('none.txt'));
    // The diff is gone: nothing changed.
    expect(calls.last.last['content'], [
      {
        'type': 'content',
        'content': {'type': 'text', 'text': 'blocked: not here'},
      },
    ]);
  });

  test('the output of a command shows while it runs', () async {
    h.script([
      {
        'tool_calls': [
          {
            'id': 't1',
            'name': 'bash',
            'input': {'command': 'echo first; while [ ! -f go ]; do sleep 0.05; done; echo second'},
          },
        ],
      },
      {'text': 'Done.'},
    ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);
    final shown = editor.nextUpdate('tool_call_update');
    final ended = editor.prompt(chat, 'go');

    final running = await shown;
    h.file('go', '');
    await ended;

    expect(running['status'], isNull);
    expect(texts(running), ['```\nfirst\n```']);
    expect(texts(editor.updatesOf(chat, 'tool_call_update').last), ['```\nfirst\nsecond\n[exit code 0]\n```']);
  });

  test('much output comes in few updates, which show its end', () async {
    final loud = h.extension('loud', '''
      den.tool({ name = "loud", description = "x", parameters = { type = "object" }, run = function(_, call)
        for i = 1, 20000 do call.output("line " .. i .. "\\n") end
        den.sleep(600)
        return "ok"
      end })
    ''');
    final [call] = await run([('loud', {})], args: ['-e', loud, '--provider', 'echo']);

    final running = call.sublist(1, call.length - 1);
    expect(running.length, inInclusiveRange(1, 30));
    final text = texts(running.last).single! as String;
    expect(text, contains('line 20000'));
    expect(text.length, lessThan(20000));
  });

  test('a model that uses an id again gets a new call in the editor', () async {
    Map<String, Object?> reply(String command) => {
      'tool_calls': [
        {
          'id': 'same',
          'name': 'bash',
          'input': {'command': command},
        },
      ],
    };
    h.script([
      reply('echo one'),
      reply('echo two'),
      {'text': 'Done.'},
    ]);
    final editor = await AcpClient.ready(h);
    final chat = await editor.open(h.workDir);

    await editor.prompt(chat, 'go');

    final ids = [for (final call in editor.updatesOf(chat, 'tool_call')) call['toolCallId']];
    expect(ids.toSet(), hasLength(2));
    expect([
      for (final end in editor.updatesOf(chat, 'tool_call_update'))
        if (end['status'] != null) end['toolCallId'],
    ], ids);
  });

  test('an image of a tool shows in the chat', () async {
    final png = img.encodePng(img.Image(width: 2, height: 2));
    File(at('a.png')).writeAsBytesSync(png);

    final [call] = await run([
      ('read', {'path': 'a.png'}),
    ]);

    expect(call.last['content'], [
      {
        'type': 'content',
        'content': {'type': 'text', 'text': startsWith('```\n[image image/png')},
      },
      {
        'type': 'content',
        'content': {'type': 'image', 'data': base64.encode(png), 'mimeType': 'image/png'},
      },
    ]);
  });
}
