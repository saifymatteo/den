import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// An extension whose tool shows the image at `input.path` and gives the model what `den.ui.image` returned.
String shower(Harness h, {List<String> capabilities = const ['fs']}) => h.extension('shower', '''
  den.tool({ name = "show", run = function(input) return "shown: " .. den.ui.image(input.path, input.text) end })
''', capabilities: capabilities);

/// The path that den makes of the relative path [name].
String at(Harness h, String name) => '${h.workDir}${Platform.pathSeparator}$name';

/// A turn in which the model calls `show` with [input].
List<Map<String, Object?>> showing(Map<String, Object?> input) => [
  {
    'tool_calls': [
      {'id': 's1', 'name': 'show', 'input': input},
    ],
  },
  {'text': 'Done.'},
];

/// Calls `show` with [input] in a new session, and returns its result and the messages `shown_image`.
Future<(Map<String, Object?>, List<Map<String, Object?>>)> show(Harness h, Map<String, Object?> input) async {
  h.script(showing(input));
  final core = await h.core(extensions: [shower(h)]);
  final messages = <Map<String, Object?>>[];
  core.messages.listen(messages.add);
  await prompt(core, 'go');
  await core.close();
  return (
    messages.singleWhere((m) => m['type'] == 'tool_result'),
    messages.where((m) => m['type'] == 'shown_image').toList(),
  );
}

void main() {
  final picture = img.Image(width: 30, height: 20);
  final formats = {
    'a.png': img.encodePng(picture),
    'a.jpg': img.encodeJpg(picture),
    'a.gif': img.encodeGif(picture),
    'a.webp': img.encodeWebP(picture),
  };

  test('an image with too many pixels is an error, and den does not decode it', () async {
    final h = Harness.create();
    final gif = img.encodeGif(picture);
    // The width and the height in the header, 10000 each.
    gif.setRange(6, 10, const [0x10, 0x27, 0x10, 0x27]);
    File('${h.workDir}/big.gif').writeAsBytesSync(gif);

    final (result, shown) = await show(h, {'path': 'big.gif'});

    expect(result['content'], contains('10000x10000 pixels; den takes up to 50 million'));
    expect(shown, isEmpty);
  });

  for (final MapEntry(key: name, value: bytes) in formats.entries) {
    test('an extension shows $name: clients get the path, a text and the size', () async {
      final h = Harness.create();
      File('${h.workDir}/$name').writeAsBytesSync(bytes);

      final (result, shown) = await show(h, {'path': name, 'text': 'The login page'});

      expect(shown, [
        {
          'type': 'shown_image',
          'from': 'shower',
          'path': at(h, name),
          'text': 'The login page',
          'width': 30,
          'height': 20,
        },
      ]);
      expect(result['content'], 'shown: ${at(h, name)}');
    });
  }

  test('the session file has the path and not the image, and the model gets only the tool result', () async {
    final h = Harness.create(context: false);
    File('${h.workDir}/a.png').writeAsBytesSync(formats['a.png']!);
    await show(h, {'path': 'a.png'});

    expect(h.entries.map((e) => e['type']), isNot(contains('image')));
    final entry = h.entries.singleWhere((e) => e['type'] == 'shown_image');
    expect(entry['data'], {
      'from': 'shower',
      'path': at(h, 'a.png'),
      'text': at(h, 'a.png'),
      'width': 30,
      'height': 20,
    });
    final history = deriveHistory(h.entries);
    expect(history.map((m) => m['role']), ['user', 'assistant', 'tool', 'assistant']);
    expect(history[2]['content'], [
      {'type': 'tool_result', 'id': 's1', 'content': 'shown: ${at(h, 'a.png')}', 'is_error': false},
    ]);

    final resumed = await h.core(extensions: [shower(h)], resume: h.logFile.path);
    final transcript = (resumed.info['transcript'] as List).cast<Map<String, Object?>>();
    expect(transcript.map((e) => e['type']), containsAllInOrder(['tool_call', 'shown_image', 'tool_result']));
  });

  test('the size is that of the upright image', () async {
    final h = Harness.create();
    final turned = img.Image(width: 30, height: 20)..exif.imageIfd.orientation = 6;
    File('${h.workDir}/a.jpg').writeAsBytesSync(img.encodeJpg(turned));

    final (_, shown) = await show(h, {'path': 'a.jpg'});

    expect((shown.single['width'], shown.single['height']), (20, 30));
  });

  test('what is no image is an error for the model, and nothing shows', () async {
    final h = Harness.create()..file('notes.png', 'hello');
    File('${h.workDir}/broken.png').writeAsBytesSync(formats['a.png']!.sublist(0, 40));
    Directory('${h.workDir}/dir.png').createSync();
    const reasons = {
      'gone.png': 'the file does not exist',
      'dir.png': 'it is no file',
      'notes.png': 'it is no PNG, JPEG, GIF or WebP image',
      'broken.png': 'den cannot decode it',
    };
    for (final MapEntry(key: path, value: reason) in reasons.entries) {
      final own = Harness.create();
      final (result, shown) = await show(own, {'path': '${h.workDir}/$path'});
      expect(result['is_error'], true, reason: path);
      expect(result['content'], endsWith('den.ui.image: cannot show ${h.workDir}/$path: $reason'));
      expect(shown, isEmpty);
    }
  });

  test('den.ui.image reads a file, so it needs the capability fs, and fs:cwd keeps it in the directory', () async {
    for (final (capabilities, problem) in [
      (<String>[], 'ui.image needs the "fs" capability'),
      (['fs:cwd'], 'is outside the working directory'),
    ]) {
      final h = Harness.create();
      final outside = '${h.root.path}/a.png';
      File(outside).writeAsBytesSync(formats['a.png']!);
      h.script(showing({'path': outside}));
      final core = await h.core(extensions: [shower(h, capabilities: capabilities)]);
      await prompt(core, 'go');
      final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
      expect(result['content'], contains(problem));
    }
  });

  test('den -p names the path and the text, without control characters', () async {
    final h = Harness.create();
    final name = Platform.isWindows ? 'a.png' : 'a\x1b]0;x\x07.png';
    File('${h.workDir}/$name').writeAsBytesSync(formats['a.png']!);
    h.script(showing({'path': name, 'text': 'The login page'}));

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', shower(h), '-p', 'go']);

    expect((code, out), (0, 'Done.\n'));
    final shown = Platform.isWindows ? 'a.png' : 'a ]0;x .png';
    expect(err, contains('den: image: The login page: ${at(h, shown)}\n'));
    expect(err, isNot(contains('\x1b')));
  });
}
