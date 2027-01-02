import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'support/fake_anthropic.dart' as anthropic;
import 'support/fake_openai.dart';
import 'support/harness.dart';

List<int> _png(int width, int height) => img.encodePng(img.Image(width: width, height: height));

const _readShot = {
  'tool_calls': [
    {
      'id': 'r1',
      'name': 'read',
      'input': {'path': 'shot.png'},
    },
  ],
};

/// Reads `shot.png` with the echo provider and returns its tool_result data.
Future<Map> _read(Harness h) async {
  h.script([
    _readShot,
    {'text': 'Seen.'},
  ]);
  final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'look']);
  expect((code, err), (0, ''));
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

/// Reads `shot.png` through the endpoint `local` and returns the exit code and stderr.
Future<(int, String)> _ask(Harness h, Map<String, Object?> entry) async {
  providersFile(h, {
    'local': {'apiKey': r'$LOCAL_KEY', ...entry},
  });
  final (code, _, err) = await h.cli(['--provider', 'local', '-p', 'look']);
  return (code, err);
}

void main() {
  test('read stores the image and logs a reference, without its bytes', () async {
    final h = Harness.create();
    final bytes = _png(30, 20);
    File('${h.workDir}/shot.png').writeAsBytesSync(bytes);

    final result = await _read(h);

    expect(result['content'], '[image image/png, 30x20]');
    final image = (result['images'] as List).single as Map;
    expect(image['media_type'], 'image/png');
    expect(File('${h.dataDir}/images/${image['id']}').readAsBytesSync(), bytes);
    expect(h.logFile.readAsStringSync(), isNot(contains(base64.encode(bytes))));
  });

  test('an image that is too large for the model APIs is scaled down', () async {
    final h = Harness.create();
    File('${h.workDir}/shot.png').writeAsBytesSync(_png(4000, 1000));

    final result = await _read(h);

    expect(result['content'], '[image image/png, 2000x500]');
    final stored = File('${h.dataDir}/images/${((result['images'] as List).single as Map)['id']}');
    expect(img.decodePng(stored.readAsBytesSync())!.width, 2000);
  });

  test('a broken image is an error result, and a text file named .png is read as text', () async {
    final broken = Harness.create();
    File('${broken.workDir}/shot.png').writeAsBytesSync(_png(30, 20).sublist(0, 40));
    final result = await _read(broken);
    expect(result['is_error'], true);
    expect(result['content'], contains('cannot decode'));
    expect(result, isNot(contains('images')));

    final text = Harness.create()..file('shot.png', 'just text');
    expect((await _read(text))['content'], 'just text');
  });

  test('a small file with too many pixels is an error result, and den does not decode it', () async {
    final h = Harness.create();
    final bytes = img.encodeGif(img.Image(width: 30, height: 20));
    // The width and the height of the canvas, 10000 each.
    bytes.setRange(6, 10, const [0x10, 0x27, 0x10, 0x27]);
    File('${h.workDir}/shot.png').writeAsBytesSync(bytes);

    final result = await _read(h);

    expect(result['is_error'], true);
    expect(result['content'], contains('10000x10000 pixels; den takes up to 50 million'));
    expect(result, isNot(contains('images')));
  });

  test('a tool_result handler that changes the text keeps the images', () async {
    final h = Harness.create();
    File('${h.workDir}/shot.png').writeAsBytesSync(_png(30, 20));
    h.script([
      _readShot,
      {'text': 'Seen.'},
    ]);
    final change = h.extension('change', 'den.on("tool_result", function() return { content = "changed" } end)');

    await h.cli(['--provider', 'echo', '-e', change, '-p', 'look']);

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], 'changed');
    expect(result['images'], hasLength(1));
  });

  group('the provider sends the bytes', () {
    late Harness h;
    late List<int> bytes;
    setUp(() {
      h = Harness.create();
      bytes = _png(30, 20);
      File('${h.workDir}/shot.png').writeAsBytesSync(bytes);
    });

    test('anthropic-messages: inside the tool result', () async {
      final up = await anthropic.FakeAnthropic.start([
        anthropic.ChatReply([
          anthropic.messageStart(input: 1, cacheRead: 0, cacheWrite: 0),
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'tool_use', 'id': 'r1', 'name': 'read', 'input': <String, Object?>{}},
          },
          {
            'type': 'content_block_delta',
            'index': 0,
            'delta': {'type': 'input_json_delta', 'partial_json': '{"path": "shot.png"}'},
          },
          {'type': 'content_block_stop', 'index': 0},
          ...anthropic.messageEnd('tool_use', output: 1),
        ]),
        anthropic.ChatReply([
          anthropic.messageStart(input: 1, cacheRead: 0, cacheWrite: 0),
          ...anthropic.textBlock(0, ['Seen.']),
          ...anthropic.messageEnd('end_turn', output: 1),
        ]),
      ]);

      final (code, err) = await _ask(h, {
        'api': 'anthropic-messages',
        'baseUrl': up.url,
        'models': [
          {'id': 'm1'},
        ],
      });

      expect(code, 0, reason: err);
      final messages = (up.calls.last.body as Map)['messages'] as List;
      final result = ((messages.last as Map)['content'] as List).single as Map;
      expect(result['content'], [
        {'type': 'text', 'text': '[image image/png, 30x20]'},
        {
          'type': 'image',
          'source': {'type': 'base64', 'media_type': 'image/png', 'data': base64.encode(bytes)},
        },
      ]);
    });

    Future<List<Object?>> openai(Map<String, Object?> model) async {
      final up = await FakeOpenAI.start([
        ChatReply([toolChunk(0, id: 'r1', name: 'read', arguments: '{"path": "shot.png"}'), finishChunk('tool_calls')]),
        ChatReply([textChunk('Seen.'), finishChunk('stop')]),
      ]);
      final (code, err) = await _ask(h, {
        'api': 'openai-completions',
        'baseUrl': up.url,
        'models': [
          {'id': 'm1', ...model},
        ],
      });
      expect(code, 0, reason: err);
      return (up.chats.last.body as Map)['messages'] as List;
    }

    test('openai-completions: in a user message after the tool result', () async {
      final messages = await openai({
        'input': ['text', 'image'],
      });

      expect(messages[messages.length - 2], containsPair('role', 'tool'));
      final content = (messages.last as Map)['content'] as List;
      expect(content.last, {
        'type': 'image_url',
        'image_url': {'url': 'data:image/png;base64,${base64.encode(bytes)}'},
      });
    });

    test('openai-completions: a model not known to take images gets a note', () async {
      final messages = await openai({});

      expect(messages.last, containsPair('role', 'tool'));
      expect((messages.last as Map)['content'], contains('the image is left out'));
    });
  });

  test('text that looks like a marker stays text', () async {
    final h = Harness.create(context: false);
    final id = '${'a' * 64}.png';
    final up = await FakeOpenAI.start([
      ChatReply([textChunk('Ok.'), finishChunk('stop')]),
    ]);
    providersFile(h, {
      'local': {
        'api': 'openai-completions',
        'baseUrl': up.url,
        'apiKey': r'$LOCAL_KEY',
        'models': [
          {'id': 'm1'},
        ],
      },
    });

    final (code, _, err) = await h.cli(['--provider', 'local', '-p', 'What is "den-image:$id" for?']);

    expect(code, 0, reason: err);
    final messages = (up.chats.single.body as Map)['messages'] as List;
    expect((messages.last as Map)['content'], 'What is "den-image:$id" for?');
  });

  test('a cut JPEG is written anew, so an API gets a whole file', () async {
    final h = Harness.create();
    final noise = img.Image(width: 200, height: 200);
    for (final pixel in noise) {
      pixel.setRgb(pixel.x * 7 % 256, pixel.y * 13 % 256, pixel.x * pixel.y % 256);
    }
    final whole = img.encodeJpg(noise);
    File('${h.workDir}/shot.png').writeAsBytesSync(whole.sublist(0, whole.length ~/ 2));

    final result = await _read(h);

    final id = ((result['images'] as List).single as Map)['id'];
    final stored = File('${h.dataDir}/images/$id').readAsBytesSync();
    expect(id, endsWith('.png'));
    expect(img.decodePng(stored)!.width, 200);
  });

  test('images that would make the request too large leave the history, oldest first', () {
    const megabyte = 1024 * 1024;
    Entry entry(int n, String type, Map<String, Object?> data) => {
      'id': 'e$n',
      'parent': n == 0 ? null : 'e${n - 1}',
      'type': type,
      'data': data,
    };
    final entries = [
      entry(0, 'user', {'text': 'go'}),
      for (var i = 0; i < 4; i++) ...[
        entry(3 * i + 1, 'assistant', {'text': 'look'}),
        entry(3 * i + 2, 'tool_call', {'id': 'c$i', 'name': 'read', 'input': <String, Object?>{}}),
        entry(3 * i + 3, 'tool_result', {
          'id': 'c$i',
          'content': 'image $i',
          'images': [
            {'id': 'x', 'media_type': 'image/png', 'bytes': 9 * megabyte},
          ],
        }),
      ],
    ];

    final results = [
      for (final m in deriveHistory(entries))
        if (m['role'] == 'tool') (m['content'] as List).single as Map,
    ];

    expect([for (final r in results) r.containsKey('images')], [false, false, true, true]);
    expect(results.first['content'], contains('no longer in the context'));
    expect((entries[3]['data'] as Map).containsKey('images'), isTrue);
  });
}
