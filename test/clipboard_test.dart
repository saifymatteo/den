import 'dart:io';

import 'package:den/den.dart';
import 'package:image/image.dart' as img;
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
