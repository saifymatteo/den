import 'dart:io';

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

void main() {
  test('/paste saves the clipboard image and sends its path with the request', () async {
    final h = Harness.create()
      ..script([
        {'text': 'A cat.'},
      ]);
    final image = img.encodePng(img.Image(width: 8, height: 8));

    _wlPaste(h, image);

    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', '/paste what is this?']);

    expect((code, out, err), (0, 'A cat.\n', ''));
    final sent = h.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
    expect(sent['label'], 'what is this? [pasted image]');
    final path = RegExp(r'The image is in (.*\.png)\.').firstMatch(sent['text'] as String)![1]!;
    expect(File(path).readAsBytesSync(), image);
  }, testOn: 'linux');

  test('/paste without an image on the clipboard says so and sends nothing', () async {
    final h = Harness.create()..script([]);

    _wlPaste(h, null);

    final (code, _, err) = await h.cli(['--provider', 'echo', '-p', '/paste']);

    expect(code, 1);
    expect(err, contains('the clipboard has no image'));
    expect(h.entries.where((e) => e['type'] == 'user'), isEmpty);
  }, testOn: 'linux');
}
