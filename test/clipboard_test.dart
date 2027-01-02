import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';

/// Gives [h] a `wl-paste` that prints [image], or fails without one.
void _wlPaste(Harness h, List<int>? image) {
  if (image != null) File('${h.root.path}/image').writeAsBytesSync(image);
  final script = File('${h.root.path}/wl-paste')..writeAsStringSync('#!/bin/sh\nexec cat "${h.root.path}/image"\n');
  Process.runSync('chmod', ['+x', script.path]);
  h.vars.addAll({'WAYLAND_DISPLAY': 'test', 'DEN_WL_PASTE': script.path});
}

/// Presses Alt+V and waits for the message that answers it.
Future<Map<String, Object?>> _paste(Core core) {
  final answer = core.messages.firstWhere((m) => m['type'] == 'insert' || m['type'] == 'error');
  core.send({'type': 'key', 'key': 'alt+v'});
  return answer;
}

Future<Map> _send(Harness h, Core core, String text) async {
  final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
  core.send({'type': 'prompt', 'text': text});
  await done;
  return core.log.entries.lastWhere((e) => e['type'] == 'user')['data'] as Map;
}

/// The paths of the images that the model gets with the prompt [sent].
List<String> _paths(Map sent) => [
  for (final m in RegExp(r'^Image #\d: (.*)$', multiLine: true).allMatches('${sent['text']}')) m[1]!,
];

void main() {
  test('each Alt+V adds an image; the prompt gets the paths of the images it still names', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Seen.'},
        {'text': 'Seen again.'},
        {'text': 'No image.'},
      ]);
    final shots = [
      for (final size in [8, 9, 10]) img.encodePng(img.Image(width: size, height: size)),
    ];
    _wlPaste(h, shots.first);
    final core = await h.core();
    for (final (i, shot) in shots.indexed) {
      _wlPaste(h, shot);
      final inserted = await _paste(core);
      expect(inserted, {'type': 'insert', 'text': '[Image #${i + 1}] ', 'image': isA<String>()});
      expect(File('${inserted['image']}').readAsBytesSync(), shot);
    }

    const text = 'Compare [Image #1] with [Image #3]';
    final sent = await _send(h, core, text);

    expect(sent['label'], text);
    expect(_paths(sent).map((p) => File(p).readAsBytesSync()), [shots[0], shots[2]]);
    // From the prompt history, also after /new.
    core.send({'type': 'command', 'name': 'new'});
    expect((await _send(h, core, 'Again [Image #2]'))['text'], contains('Image #2: '));
    expect(await _send(h, core, 'About [Image #9]'), {'text': 'About [Image #9]'});
  }, testOn: 'linux');

  test('a pasted image goes to a temp directory that only the user can enter, not to the data directory', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Seen.'},
      ]);
    _wlPaste(h, img.encodePng(img.Image(width: 8, height: 8)));
    final core = await h.core();
    await _paste(core);

    final path = _paths(await _send(h, core, 'Look at [Image #1]')).single;

    final dir = File(path).parent;
    expect(dir.parent.path, h.root.path, reason: 'TMPDIR of the harness');
    expect(dir.statSync().modeString(), 'rwx------');
    expect(Directory('${h.dataDir}/clipboard').existsSync(), isFalse);
  }, testOn: 'linux');

  test('Alt+V in the text field of a form: the image alone is the answer, and it reaches the model', () async {
    final h = Harness.create(context: false)
      ..script([
        {
          'text': '',
          'tool_calls': [
            {'id': 'c1', 'name': 'ask', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Nice color.'},
      ]);
    final shot = img.encodePng(img.Image(width: 8, height: 8));
    _wlPaste(h, shot);
    final ext = h.extension(
      'asker',
      '''
      den.tool({ name = "ask", run = function()
        local options = { { value = "r", label = "Red" } }
        local result = den.ui.form({ questions = { { id = "color", prompt = "Which color?", options = options } } })
        return { content = "color", images = { den.fs.image(result.answers.color.own.images[1].path) } }
      end })
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(extensions: [ext], forms: true);
    Future<void> message(String type) => core.messages.firstWhere((m) => m['type'] == type);

    await testNocterm('form', (tester) async {
      await tester.pumpComponent(DenTui(messages: core.messages, send: core.send, info: core.info));
      final form = message('form');
      await tester.enterText('go');
      await tester.sendEnter();
      await form;
      await tester.pump();
      await tester.enterText('2');
      final inserted = message('insert');
      await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyV, modifiers: ModifierKeys(alt: true)));
      await inserted;
      await tester.pump();
      expect(tester.terminalState, containsText('› [Image #1]'));
      final end = message('turn_end');
      await tester.sendEnter();
      await end;
    });

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['images'], [
      {'id': isA<String>(), 'media_type': 'image/png', 'bytes': shot.length},
    ]);
  }, testOn: 'linux');

  test('a pasted image works after /reload, in a sent prompt and in one that waits in the input', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Seen.'},
        {'text': 'Seen again.'},
      ]);
    final shots = [
      for (final size in [8, 9, 10]) img.encodePng(img.Image(width: size, height: size)),
    ];
    _wlPaste(h, shots.first);
    final core = await h.core();
    for (final shot in shots.take(2)) {
      _wlPaste(h, shot);
      await _paste(core);
    }
    final sent = _paths(await _send(h, core, 'Look at [Image #1]')).single;
    // The images are not of one session: the input keeps its text after /new.
    core.send({'type': 'command', 'name': 'new'});
    for (var reloads = 0; reloads < 2; reloads++) {
      final reloaded = core.messages.firstWhere((m) => m['type'] == 'loaded');
      core.send({'type': 'command', 'name': 'reload'});
      await reloaded;
    }

    expect(File(sent).readAsBytesSync(), shots[0]);
    _wlPaste(h, shots[2]);
    expect((await _paste(core))['text'], '[Image #3] ');
    final paths = _paths(await _send(h, core, 'Compare [Image #2] with [Image #3]'));
    expect(paths.map((p) => File(p).readAsBytesSync()), [shots[1], shots[2]]);
  }, testOn: 'linux');

  test('Alt+V without an image on the clipboard says so and inserts nothing', () async {
    final h = Harness.create();
    _wlPaste(h, null);

    expect((await _paste(await h.core()))['message'], contains('the clipboard has no image'));
  }, testOn: 'linux');
}
