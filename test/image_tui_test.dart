import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:den/den.dart';
import 'package:den/src/tui/link.dart';
import 'package:image/image.dart' as img;
import 'package:nocterm/nocterm.dart' show Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'shown_image_test.dart' show at, shower;
import 'support/fake_terminal.dart';
import 'support/harness.dart';
import 'tui_test.dart' show submit;

typedef _Command = ({Map<String, String> keys, String data});

Uint8List _png(int width, int height) => img.encodePng(img.Image(width: width, height: height));

/// The first marks of the list of the Kitty graphics protocol, for 0, 1 and 2.
const _marks = ['\u0305', '\u030d', '\u030e'];

/// A session in which the model shows [paths], one after the other, and then says `Done.`
Future<Core> _session(Harness h, List<String> paths) {
  h.script([
    {
      'tool_calls': [
        for (final (i, path) in paths.indexed)
          {
            'id': 's$i',
            'name': 'show',
            'input': {'path': path, 'text': 'Shot $i'},
          },
      ],
    },
    {'text': 'Done.'},
    {'text': 'More.'},
  ]);
  return h.core(extensions: [shower(h)]);
}

Future<void> _open(NoctermTester tester, Core core, FakeTerminal terminal) async {
  await terminal.start();
  terminal.commands();
  await tester.pumpComponent(
    DenTui(messages: core.messages, send: core.send, info: core.info, images: terminal.images),
  );
}

/// The commands until [count] images are in the terminal: an isolate reads them.
Future<List<_Command>> _sent(NoctermTester tester, FakeTerminal terminal, {int count = 1}) async {
  final all = <_Command>[];
  for (var tries = 0; tries < 500; tries++) {
    all.addAll(terminal.commands());
    if (all.where((c) => c.keys['a'] == 'p').length >= count) return all;
    await tester.pump(const Duration(milliseconds: 10));
  }
  fail('the terminal got no image: $all');
}

/// The lines of the screen without the sidebar.
List<String> _lines(NoctermTester tester) => [
  for (final line in tester.terminalState.getText().split('\n')) line.split('│').first.trimRight(),
];

int _rowOf(NoctermTester tester, String text) => _lines(tester).indexWhere((l) => l.contains(text));

/// The size and the data of the one image in [commands].
img.Image _imageIn(List<_Command> commands) {
  final data = commands.where((c) => c.keys['a'] == 't' || !c.keys.containsKey('a')).map((c) => c.data).join();
  return img.decodePng(base64.decode(data))!;
}

void main() {
  test('Ghostty gets an image once, and placeholders in the transcript stand for it', () async {
    final h = Harness.create();
    File('${h.workDir}/a.png').writeAsBytesSync(_png(100, 40));
    final core = await _session(h, ['a.png']);
    final terminal = FakeTerminal.ghostty();
    // A wide screen: the path of the temp directory is long on macOS, and must not wrap.
    await testNocterm('image', size: const Size(200, 25), (tester) async {
      await _open(tester, core, terminal);
      await submit(tester, core, 'go');
      final commands = await _sent(tester, terminal);

      final id = int.parse(commands.first.keys['i']!);
      expect(commands.first.keys, {'a': 't', 'f': '100', 'i': '$id', 'q': '2', 'm': '0'});
      expect(base64.decode(commands.first.data), _png(100, 40));
      // 100 x 40 pixels in cells of 10 x 20.
      expect(commands.last.keys, {'a': 'p', 'U': '1', 'i': '$id', 'c': '10', 'r': '2', 'q': '2'});

      final top = _rowOf(tester, 'Shot 0') + 1;
      for (final (row, column) in [(0, 0), (1, 2)]) {
        final cell = tester.terminalState.getCellAt(1 + column, top + row)!;
        expect(cell.char, startsWith('\u{10EEEE}${_marks[row]}${_marks[column]}'));
        expect(cell.style.color!.toAnsi(), '\x1b[38;5;${id & 0xff}m');
      }
      expect(tester.terminalState.getCellAt(11, top)!.char, ' ');
      expect(tester.terminalState.getCellAt(1, top + 2)!.char, ' ');

      await submit(tester, core, 'more');
      expect(terminal.commands(), isEmpty, reason: 'the terminal has it already');
    });
  });

  test('the path over the image is a link that opens the file', () async {
    final h = Harness.create();
    File('${h.workDir}/a b.png').writeAsBytesSync(_png(10, 20));
    final core = await _session(h, ['a b.png']);
    await testNocterm('link', size: const Size(200, 25), (tester) async {
      await _open(tester, core, FakeTerminal());
      await submit(tester, core, 'go');
      final line = _rowOf(tester, 'Shot 0 · ');
      expect(_lines(tester)[line].trim(), 'Shot 0 · ${at(h, 'a b.png')}');
      final color = tester.terminalState.getCellAt(12, line)!.style.color! as LinkColor;
      expect(color.target, '${Uri.file(at(h, 'a b.png'))}');
      expect(color.target, endsWith('/a%20b.png'));
    });
  });

  group('den draws an image in', () {
    // The answers are those of the real terminals.
    const ok = 'i=32,e=T,U=1;OK';
    final terminals = {
      'Ghostty': (FakeTerminal.ghostty(), true),
      'kitty 0.51': (FakeTerminal(name: 'kitty(0.51.1)', graphics: 'OK', placeholders: ok), true),
      'kitty 0.28, which has no question for placeholders': (
        FakeTerminal(name: 'kitty(0.28.1)', graphics: 'OK', placeholders: 'i=32;OK'),
        true,
      ),
      'another terminal that says that it has placeholders': (
        FakeTerminal(name: 'new 1.0', graphics: 'OK', placeholders: ok),
        true,
      ),
      'tmux with passthrough': (
        FakeTerminal(
          name: 'ghostty 1.4.0',
          graphics: 'OK',
          placeholders: 'i=32;EINVAL: invalid action',
          tmux: (passthrough: true),
        ),
        true,
      ),
      'no tmux without passthrough': (
        FakeTerminal(name: 'ghostty 1.4.0', graphics: 'OK', placeholders: ok, tmux: (passthrough: false)),
        false,
      ),
      'no kitty 0.27, which has no placeholders': (
        FakeTerminal(name: 'kitty(0.27.1)', graphics: 'OK', placeholders: 'i=32;OK'),
        false,
      ),
      'no Ghostty whose images are off': (FakeTerminal(name: 'ghostty 1.4.0'), false),
      'no WezTerm, which has images and no placeholders': (
        FakeTerminal(name: 'WezTerm 20240203', graphics: 'OK', placeholders: 'i=32;OK'),
        false,
      ),
    };
    for (final MapEntry(key: name, value: (terminal, draws)) in terminals.entries) {
      test(name, () async {
        await terminal.start();
        expect(terminal.images.draws, draws);
        expect(terminal.keys.join(), '', reason: 'no answer is a key');
      });
    }

    test('no terminal that does not tell its name, and that one gets no graphics command', () async {
      // Terminal.app shows such a command as text.
      final terminal = FakeTerminal();
      await terminal.start();
      expect('${terminal.written}', '\x1b[>q');
      expect(terminal.images.draws, false);
    });
  });

  test('an answer in two reads is no key, and the keys around it arrive', () async {
    final terminal = FakeTerminal(name: null);
    await terminal.start();
    terminal
      ..type('a\x1bP>|ghos')
      ..type('tty 1.4.0\x1b')
      ..type('\\b')
      ..type('\x1b_Gi=31;OK\x1b\\c');
    expect(terminal.keys.join(), 'abc');
    expect(terminal.images.draws, true);
  });

  test('tmux gets each command in a wrapper', () async {
    final h = Harness.create();
    File('${h.workDir}/a.png').writeAsBytesSync(_png(100, 40));
    final core = await _session(h, ['a.png']);
    final terminal = FakeTerminal(name: 'ghostty 1.4.0', graphics: 'OK', tmux: (passthrough: true));
    await testNocterm('tmux', (tester) async {
      await _open(tester, core, terminal);
      await submit(tester, core, 'go');
      expect((await _sent(tester, terminal)).map((c) => c.keys['a']), ['t', 'p']);
    });
  });

  test('another size of a cell deletes the old size of the image before the new one', () async {
    final h = Harness.create();
    File('${h.workDir}/a.png').writeAsBytesSync(_png(100, 40));
    final core = await _session(h, ['a.png']);
    final terminal = FakeTerminal.ghostty();
    await testNocterm('resize', (tester) async {
      await _open(tester, core, terminal);
      await submit(tester, core, 'go');
      final id = (await _sent(tester, terminal)).first.keys['i'];

      terminal
        ..cell = (5, 10)
        ..resize();
      await terminal.settle();
      expect(
        [for (final c in await _sent(tester, terminal)) c.keys],
        [
          {'a': 'd', 'd': 'i', 'i': id, 'q': '2'},
          {'a': 'p', 'U': '1', 'i': id, 'c': '20', 'r': '4', 'q': '2'},
        ],
      );
    });
  });

  test('a new session and the exit delete each image from the terminal', () async {
    final h = Harness.create();
    for (final name in ['a.png', 'b.png']) {
      File('${h.workDir}/$name').writeAsBytesSync(_png(100, name == 'a.png' ? 40 : 20));
    }
    final core = await _session(h, ['a.png', 'b.png']);
    final terminal = FakeTerminal.ghostty();
    Set<String?> deleted(List<_Command> commands) => {
      for (final c in commands)
        if (c.keys case {'a': 'd', 'd': 'I'}) c.keys['i'],
    };
    await testNocterm('exit', (tester) async {
      await _open(tester, core, terminal);
      await submit(tester, core, 'go');
      final ids = {for (final c in await _sent(tester, terminal, count: 2)) c.keys['i']};
      expect(ids, hasLength(2));

      final id = core.log.sessionId;
      for (final command in ['new', 'resume $id']) {
        final opened = core.messages.firstWhere((m) => m['type'] == 'session');
        final [name, ...args] = command.split(' ');
        core.send({'type': 'command', 'name': name, 'args': args.join()});
        await opened;
        await tester.pump();
        if (name == 'new') expect(deleted(terminal.commands()), ids);
      }
      final again = {for (final c in await _sent(tester, terminal, count: 2)) c.keys['i']};
      terminal.backend.writeRaw('\x1b[?1049l');
      expect('${terminal.written}', endsWith('\x1b[?1049l'));
      expect(deleted(terminal.commands()), again);
      await tester.pump();
      expect(terminal.commands(), isEmpty);
    });
  });

  test('the text under an image does not move when den has read the image', () async {
    final h = Harness.create();
    File('${h.workDir}/a.png').writeAsBytesSync(_png(300, 200));
    final core = await _session(h, ['a.png']);
    final terminal = FakeTerminal.ghostty();
    await testNocterm('jump', size: const Size(100, 50), (tester) async {
      await _open(tester, core, terminal);
      await submit(tester, core, 'go');
      expect(terminal.commands(), isEmpty, reason: 'the isolate still reads');
      final before = _rowOf(tester, 'Done.') - _rowOf(tester, 'Shot 0');
      await _sent(tester, terminal);
      expect(before, greaterThan(10));
      expect(_rowOf(tester, 'Done.') - _rowOf(tester, 'Shot 0'), before);
    });
  });

  test('a file that is gone shows its path and the reason, also after a resume', () async {
    final h = Harness.create();
    File('${h.workDir}/a.png').writeAsBytesSync(_png(300, 200));
    final first = await _session(h, ['a.png']);
    final done = first.messages.firstWhere((m) => m['type'] == 'turn_end');
    first.send({'type': 'prompt', 'text': 'go'});
    await done;
    await first.close();
    File('${h.workDir}/a.png').deleteSync();

    for (final terminal in [FakeTerminal.ghostty(), FakeTerminal()]) {
      final core = await h.core(extensions: [shower(h)], resume: first.log.file.path);
      await testNocterm('gone', size: const Size(200, 40), (tester) async {
        await _open(tester, core, terminal);
        final row = _rowOf(tester, 'Shot 0');
        expect(_lines(tester)[row].trim(), 'Shot 0 · ${at(h, 'a.png')} · the file does not exist');
        expect(_lines(tester)[row + 2].trim(), 'Done.');
        expect(terminal.commands(), isEmpty);
      });
      await core.close();
    }
  });

  test('a path with control characters sends none of them to the terminal', () async {
    final h = Harness.create();
    const name = 'a\x1b]0;x\x07\u009b.png';
    File('${h.workDir}/$name').writeAsBytesSync(_png(10, 20));
    final core = await _session(h, [name]);
    await testNocterm('control', size: const Size(200, 25), (tester) async {
      await _open(tester, core, FakeTerminal());
      await submit(tester, core, 'go');
      final row = _rowOf(tester, 'Shot 0 · ');
      expect(_lines(tester)[row].trim(), endsWith('a ]0;x  .png'));
      final color = tester.terminalState.getCellAt(12, row)!.style.color! as LinkColor;
      expect(color.target, endsWith('/a%1B%5D0;x%07%C2%9B.png'));
    });
  }, testOn: '!windows');

  group('the terminal gets a PNG of', () {
    final wide = img.Image(width: 4000, height: 1000);
    final turned = img.Image(width: 40, height: 20)..exif.imageIfd.orientation = 6;
    final frames = img.Image(width: 30, height: 20)
      ..addFrame(img.Image(width: 30, height: 20)..clear(img.ColorRgb8(255, 0, 0)));
    for (final (name, bytes, (width, height), size) in [
      ('large.jpg', img.encodeJpg(wide), (1600, 400), ('78', '10')),
      ('turned.jpg', img.encodeJpg(turned), (20, 40), ('2', '2')),
      ('moving.gif', img.encodeGif(frames), (30, 20), ('3', '1')),
      ('a.webp', img.encodeWebP(img.Image(width: 30, height: 20)), (30, 20), ('3', '1')),
      // The list of marks ends at 297.
      ('tall.png', _png(100, 20000), (30, 6000), ('3', '297')),
    ]) {
      test(name, () async {
        final h = Harness.create();
        File('${h.workDir}/$name').writeAsBytesSync(bytes);
        final core = await _session(h, [name]);
        final terminal = FakeTerminal.ghostty();
        await testNocterm(name, (tester) async {
          await _open(tester, core, terminal);
          await submit(tester, core, 'go');
          final commands = await _sent(tester, terminal);
          final sent = _imageIn(commands);
          expect((sent.width, sent.height, sent.numFrames), (width, height, 1));
          expect(sent.getPixel(0, 0).r, lessThan(10), reason: 'the first frame is black');
          expect((commands.last.keys['c'], commands.last.keys['r']), size);
        });
      });
    }
  });
}
