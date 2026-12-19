import 'dart:async';
import 'dart:convert';

import 'package:den/src/tui/backend.dart';
import 'package:nocterm/nocterm.dart';
import 'package:test/test.dart';

/// A backend that only feeds input.
class _Input implements TerminalBackend {
  final input = StreamController<List<int>>();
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

  test('raw mode turns off icrnl and the exit restores the saved tty settings once', () {
    final calls = <String>[];
    final backend = DenBackend(_Input(), (args) {
      calls.add(args);
      return args == '-g' ? 'saved-settings' : '';
    });

    backend.enableRawMode();
    expect(calls, ['-g', '-icrnl']);

    // Nocterm can call disableRawMode more than once on shutdown.
    backend
      ..disableRawMode()
      ..disableRawMode();
    expect(calls, ['-g', '-icrnl', 'saved-settings']);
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
