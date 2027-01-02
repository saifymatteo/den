import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/fake_openai.dart';
import 'support/harness.dart';

/// A PNG image whose color is [red], so that two of them differ.
List<int> _png(int red) => img.encodePng(img.fill(img.Image(width: 30, height: 20), color: img.ColorRgb8(red, 0, 0)));

/// The reply that reads the image [name].
ChatReply _reads(String name) => ChatReply([
  toolChunk(0, id: 'r-$name', name: 'read', arguments: jsonEncode({'path': name})),
  finishChunk('tool_calls'),
]);

final _says = ChatReply([textChunk('Seen.'), finishChunk('stop')]);

/// A model that takes images and answers with [replies].
Future<FakeOpenAI> _model(Harness h, List<ChatReply> replies) async {
  final up = await FakeOpenAI.start(replies);
  providersFile(h, {
    'local': {
      'api': 'openai-completions',
      'baseUrl': up.url,
      'apiKey': r'$LOCAL_KEY',
      'models': [
        {
          'id': 'm1',
          'input': ['text', 'image'],
        },
      ],
    },
  });
  return up;
}

/// The images in the last request, as base64 texts.
List<String> _sentImages(FakeOpenAI up) => [
  for (final message in _sent(up))
    if (message['content'] case final List<Object?> blocks)
      for (final block in blocks.cast<Map<Object?, Object?>>())
        if (block['image_url'] case {'url': final String url}) url.split(',').last,
];

List<Map<Object?, Object?>> _sent(FakeOpenAI up) =>
    ((up.chats.last.body as Map)['messages'] as List).cast<Map<Object?, Object?>>();

List<Map<String, Object?>> _entries(File log) => [
  for (final line in log.readAsLinesSync()) jsonDecode(line) as Map<String, Object?>,
];

List<Map<Object?, Object?>> _images(File log) => [
  for (final e in _entries(log))
    if (e['type'] == 'image') e['data'] as Map,
];

/// Sends [message] and waits for the end of the command. An `error` fails the test.
Future<void> _command(Core core, Map<String, Object?> message) async {
  final end = core.messages.firstWhere((m) {
    expect(m['type'], isNot('error'), reason: '$m');
    return m['type'] == 'command_end';
  });
  core.send(message);
  await end;
}

/// Turns the session [log] into one of an older den: its images are files in [dataDir].
void _makeOld(File log, String dataDir) {
  final lines = log.readAsLinesSync();
  for (final image in _images(log)) {
    File('$dataDir/images/${image['id']}')
      ..createSync(recursive: true)
      ..writeAsBytesSync(base64.decode(image['data'] as String));
  }
  log.writeAsStringSync(
    [
      for (final line in lines)
        if ((jsonDecode(line) as Map)['type'] != 'image') '$line\n',
    ].join(),
  );
}

void main() {
  late Harness h;
  final (red, blue) = (_png(200), _png(10));

  setUp(() {
    h = Harness.create();
    File('${h.workDir}/red.png').writeAsBytesSync(red);
    File('${h.workDir}/blue.png').writeAsBytesSync(blue);
  });

  test('a session file holds each image once, and the images directory is not used', () async {
    final up = await _model(h, [_reads('red.png'), _reads('red.png'), _reads('blue.png'), _says]);
    final core = await h.core(provider: 'local');

    final seen = await prompt(core, 'look');

    expect(_sentImages(up), [base64.encode(red), base64.encode(red), base64.encode(blue)]);
    final stored = _images(h.logFile);
    expect([for (final image in stored) image['data']], [base64.encode(red), base64.encode(blue)]);
    expect(stored.first, containsPair('media_type', 'image/png'));
    expect(stored.first, containsPair('bytes', red.length));
    expect(Directory('${h.dataDir}/images').existsSync(), isFalse);

    // Only the references go anywhere else.
    final results = _entries(h.logFile).where((e) => e['type'] == 'tool_result').map((e) => e['data'] as Map);
    expect(((results.first['images'] as List).single as Map)['id'], stored.first['id']);
    expect(jsonEncode([seen, core.info]), isNot(contains(base64.encode(red))));
  });

  test('a session file that is copied alone to another data directory goes on with its images', () async {
    final up = await _model(h, [_reads('red.png'), _says, _says]);
    final core = await h.core(provider: 'local');
    await prompt(core, 'look');
    await core.close();
    final copy = '${h.root.path}/elsewhere/sessions/copy.jsonl';
    File(copy).createSync(recursive: true);
    h.logFile.copySync(copy);
    Directory(h.dataDir).deleteSync(recursive: true);
    File('${h.workDir}/red.png').deleteSync();

    final resumed = await h.core(provider: 'local', dataDir: '${h.root.path}/elsewhere', resume: 'copy');
    await prompt(resumed, 'and now?');

    expect(_sentImages(up), [base64.encode(red)]);
    expect(resumed.log.warnings, isEmpty);
    expect(_images(File(copy)), hasLength(1));
  });

  test('/fork takes the images of its branch only, and /tree finds an image from any branch', () async {
    final up = await _model(h, [_reads('red.png'), _says, _reads('red.png'), _reads('blue.png'), _says, _says, _says]);
    final core = await h.core(provider: 'local');
    await prompt(core, 'first');
    final first = core.log.entries.firstWhere((e) => e['type'] == 'user')['id'];

    // The other branch names the red image, which the first one brought into the log.
    await _command(core, {'type': 'tree', 'go': first});
    await prompt(core, 'second');
    final original = core.log.file;
    expect(_images(original), hasLength(2));

    await _command(core, {'type': 'command', 'name': 'fork'});
    await prompt(core, 'in the fork');
    expect(_sentImages(up), [base64.encode(red), base64.encode(blue)]);
    expect(_images(core.log.file), _images(original));

    // Back in the original: a fork of the first branch has no use for the blue image.
    await _command(core, {
      'type': 'command',
      'name': 'resume',
      'args': original.uri.pathSegments.last.split('.').first,
    });
    final reply = core.log.entries.firstWhere((e) => e['type'] == 'assistant' && (e['data'] as Map)['text'] == 'Seen.');
    await _command(core, {'type': 'tree', 'go': reply['id']});
    await _command(core, {'type': 'command', 'name': 'fork'});
    await prompt(core, 'in the other fork');
    expect(_sentImages(up), [base64.encode(red)]);
    expect([for (final image in _images(core.log.file)) image['data']], [base64.encode(red)]);
  });

  test('an older session takes its images from the images directory when it goes on', () async {
    final up = await _model(h, [_reads('red.png'), _says, _reads('blue.png'), _says, _says, _says]);
    final core = await h.core(provider: 'local');
    await prompt(core, 'first');
    final first = core.log.entries.firstWhere((e) => e['type'] == 'user')['id'];
    await _command(core, {'type': 'tree', 'go': first});
    await prompt(core, 'second');
    await core.close();
    final log = h.logFile;
    _makeOld(log, h.dataDir);
    final session = log.uri.pathSegments.last.split('.').first;
    final old = Directory('${h.dataDir}/images');
    expect(old.listSync(), hasLength(2));

    final resumed = await h.core(provider: 'local', resume: session);
    await prompt(resumed, 'on');

    expect(_sentImages(up), [base64.encode(blue)]);
    // Those of every branch, and the directory stays for the sessions that nobody opened.
    expect({for (final image in _images(log)) image['data']}, {base64.encode(red), base64.encode(blue)});
    expect(old.listSync(), hasLength(2));
    await resumed.close();
    old.deleteSync(recursive: true);

    await prompt(await h.core(provider: 'local', resume: session), 'and on');
    expect(_sentImages(up), [base64.encode(blue)]);
    expect(_images(log), hasLength(2));
  });

  test('an image that is gone becomes a note for the model, and the other ones stay', () async {
    final up = await _model(h, [_reads('red.png'), _reads('blue.png'), _says, _says, _says]);
    final core = await h.core(provider: 'local');
    await prompt(core, 'look');
    await core.close();
    final log = h.logFile;
    final session = log.uri.pathSegments.last.split('.').first;
    _makeOld(log, h.dataDir);
    final id = '${sha256.convert(red)}.png';
    File('${h.dataDir}/images/$id').deleteSync();

    final resumed = await h.core(provider: 'local', resume: session);
    final seen = await prompt(resumed, 'on');

    expect(seen.last['text'], 'Seen.');
    expect(_sentImages(up), [base64.encode(blue)]);
    final results = _sent(up).where((m) => m['role'] == 'tool').map((m) => m['content']).toList();
    expect(results.first, '[image image/png, 30x20]\n[this image is gone; read it again if needed]');
    expect(results.last, '[image image/png, 30x20]');
    final before = _sent(up);
    await prompt(resumed, 'and on');
    expect(_sent(up).take(before.length), before, reason: 'the prompt cache holds');
  });

  test('a list of sessions and a resume read what stands after a large image, and a cut image is skipped', () async {
    final random = Random(1);
    final noise = img.Image(width: 500, height: 400);
    for (final pixel in noise) {
      pixel.setRgb(random.nextInt(256), random.nextInt(256), random.nextInt(256));
    }
    final large = img.encodePng(noise);
    File('${h.workDir}/large.png').writeAsBytesSync(large);
    final up = await _model(h, [_reads('large.png'), _reads('red.png'), _says, _says]);
    final core = await h.core(provider: 'local');
    await prompt(core, 'look');
    await _command(core, {'type': 'command', 'name': 'name', 'args': 'after the images'});
    await core.close();
    final log = h.logFile;
    final image = log.readAsLinesSync().firstWhere((line) => line.contains('"type":"image"'));
    log.writeAsStringSync(image.substring(0, image.length ~/ 2), mode: FileMode.append); // a crash during a write

    final other = await h.core(provider: 'local');
    expect(other.sessions.map((s) => s['label']), ['after the images']);
    final resumed = await h.core(provider: 'local', resume: log.uri.pathSegments.last.split('.').first);
    await prompt(resumed, 'on');

    expect(_sentImages(up), [base64.encode(large), base64.encode(red)]);
    expect(resumed.log.warnings.single, contains('is not a valid entry'));
  });

  test('den.session.read gives an extension a session with more images than fit in its memory', () async {
    final up = await _model(h, [_reads('red.png'), _says]);
    final copies = h.extension(
      'copies',
      '''
      den.command("copies", function()
        den.fs.write("copy.jsonl", den.session.read("session.jsonl"))
        local found, problem = pcall(den.session.read, "none.jsonl")
        return tostring(found) .. " " .. problem
      end)
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(provider: 'local', extensions: [copies]);
    await prompt(core, 'look');
    expect(_sentImages(up), hasLength(1));
    final written = h.logFile.readAsLinesSync();
    String withData(String line, int bytes) {
      final entry = jsonDecode(line) as Map;
      (entry['data'] as Map)
        ..['bytes'] = bytes
        ..['data'] = 'A' * (bytes ~/ 3 * 4);
      return jsonEncode(entry);
    }

    final image = written.firstWhere((line) => line.contains('"type":"image"'));
    final large = withData(image, 52500000);
    final cutImage = large.substring(0, large.length ~/ 2);
    // Another den is in the middle of a "é".
    final cut = utf8.encode('{"id":"1","parent":null,"type":"user","ts":"","data":{"text":"é').toList()..removeLast();
    h.file('session.jsonl', [...written, large, cutImage, ''].join('\n'));
    File('${h.workDir}/session.jsonl').writeAsBytesSync(cut, mode: FileMode.append);

    final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == 'copies');
    core.send({'type': 'command', 'name': 'copies'});

    expect((await end)['text'], startsWith('false den.session.read: Cannot open file: none.jsonl'));
    final copy = File('${h.workDir}/copy.jsonl').readAsLinesSync();
    final noData = withData(image, 0);
    String withoutSize(String line) => line.replaceFirst(RegExp(r'"bytes":\d+'), '"bytes":0');
    expect(copy.take(copy.length - 1).map(withoutSize), [
      for (final line in [...written, large, large]) line.contains('"type":"image"') ? noData : withoutSize(line),
    ]);
    expect(copy.last, startsWith('{"id":"1","parent":null,"type":"user"'));
  });

  test('an image of an inner call is in the session only when the result of the tool names it', () async {
    final call = ChatReply([toolChunk(0, id: 'o1', name: 'both', arguments: '{}'), finishChunk('tool_calls')]);
    final up = await _model(h, [call, _says]);
    final both = h.extension(
      'both',
      '''
      den.tool({ name = "both", description = "", parameters = { type = "object" }, run = function(_, call)
        local red = call.run("read", { path = "red.png" })
        call.run("read", { path = "blue.png" })
        return { content = "only red", images = red.images }
      end })
    ''',
      capabilities: ['tools'],
    );

    await prompt(await h.core(provider: 'local', extensions: [both]), 'look');

    expect(_sentImages(up), [base64.encode(red)]);
    expect([for (final image in _images(h.logFile)) image['data']], [base64.encode(red)]);
  });
}
