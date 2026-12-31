import 'dart:async';
import 'dart:convert';

import 'package:den/src/tui/backend.dart';
import 'package:nocterm/nocterm.dart';
import 'package:test/test.dart';

/// A backend that only feeds input.
class _Input implements TerminalBackend {
  final input = StreamController<List<int>>();
  final written = <String>[];
  @override
  void writeRaw(String data) => written.add(data);
  @override
  Stream<List<int>> get inputStream => input.stream;
  @override
  void enableRawMode() {}
  @override
  void disableRawMode() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('the terminal shows a frame only when it is complete; other output passes as it is', () {
    final fake = _Input();
    DenBackend(fake)
      ..writeRaw('\x1b[2;15He\x1b[39;2H')
      ..writeRaw('\x1b[?25l');
    expect(fake.written, ['\x1b[?2026h\x1b[2;15He\x1b[39;2H\x1b[?2026l', '\x1b[?25l']);
  });

  test('a lone line feed (ctrl+j without extended keys) reads as the ctrl+j key, not enter', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add([0x0a])
      ..add([0x0d])
      ..add(utf8.encode('pasted\nlines'));
    await fake.input.close();

    expect(await reads, ['\x1b[106;5u', '\r', 'pasted\nlines']);
  });

  test('Ctrl+Home and Ctrl+End read as keys Nocterm can parse (#70)', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add(utf8.encode('\x1b[1;5H'))
      ..add(utf8.encode('\x1b[1;5F'))
      ..add(utf8.encode('\x1b[F'));
    await fake.input.close();

    expect(await reads, ['\x1b[57423;5u', '\x1b[57424;5u', '\x1b[F']);
  });

  test('Alt+Backspace without extended keys (ESC DEL) reads as a key Nocterm can parse', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add([0x1b, 0x7f])
      ..add([0x7f]);
    await fake.input.close();

    expect(await reads, ['\x1b[127;3u', '\x7f']);
  });

  test('F1 to F4 of a terminal with the kitty keyboard protocol read as keys Nocterm can parse', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    for (final key in ['\x1b[P', '\x1b[Q', '\x1b[13~', '\x1b[S', '\x1b[15~']) {
      fake.input.add(utf8.encode(key));
    }
    await fake.input.close();

    expect(await reads, ['\x1bOP', '\x1bOQ', '\x1bOR', '\x1bOS', '\x1b[15~']);
  });

  test('a wheel report never reads as a button press: sideways ones go, modifiers come off', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add(utf8.encode('\x1b[<67;5;8M'))
      ..add(utf8.encode('\x1b[<64;5;8M\x1b[<66;5;8M\x1b[<65;5;8M'))
      ..add(utf8.encode('\x1b[<68;5;8M\x1b[<81;5;8M'))
      ..add(utf8.encode('\x1b[<0;5;8M\x1b[<35;6;8M\x1b[<0;6;8m'))
      ..add(utf8.encode('é'));
    await fake.input.close();

    expect(await reads, [
      '\x1b[<64;5;8M\x1b[<65;5;8M',
      '\x1b[<64;5;8M\x1b[<65;5;8M',
      '\x1b[<0;5;8M\x1b[<35;6;8M\x1b[<0;6;8m',
      'é',
    ]);
  });

  test('text and Enter in one read (a fast burst) give the text, then Enter on its own (#62)', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add(utf8.encode('hello\r'))
      ..add(utf8.encode('a\rb'));
    await fake.input.close();

    expect(await reads, ['hello', '\r', 'a', '\r', 'b']);
  });

  test('a carriage return inside a bracketed paste stays text, also across reads', () async {
    final fake = _Input();
    final reads = DenBackend(fake).inputStream!.map(utf8.decode).toList();
    fake.input
      ..add(utf8.encode('\x1b[200~a\rb'))
      ..add(utf8.encode('c\rd\x1b[201~\r'));
    await fake.input.close();

    expect(await reads, ['\x1b[200~a\rb', 'c\rd\x1b[201~', '\r']);
  });

  test('raw mode turns off icrnl and iexten, and the exit restores the saved tty settings once', () {
    final calls = <String>[];
    final backend = DenBackend(_Input(), (args) {
      calls.add(args);
      return args == '-g' ? 'saved-settings' : '';
    });

    backend.enableRawMode();
    expect(calls, ['-g', '-icrnl -iexten']);

    // Nocterm can call disableRawMode more than once on shutdown.
    backend
      ..disableRawMode()
      ..disableRawMode();
    expect(calls, ['-g', '-icrnl -iexten', 'saved-settings']);
  });

  test('raw mode leaves icrnl on when the settings cannot be saved', () {
    final calls = <String>[];
    final backend = DenBackend(_Input(), (args) {
      calls.add(args);
      return null;
    });

    backend
      ..enableRawMode()
      ..disableRawMode();
    expect(calls, ['-g']);
  });
}
