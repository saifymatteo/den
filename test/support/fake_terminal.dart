import 'dart:async';
import 'dart:convert';

import 'package:den/src/tui/backend.dart';
import 'package:den/src/tui/terminal_images.dart';
import 'package:nocterm/nocterm.dart' show Size, TerminalBackend;

/// A terminal behind the real [DenBackend]: it keeps what den writes, and answers the questions about images as the
/// terminal of its [name] does.
class FakeTerminal implements TerminalBackend {
  /// [name]: null for a terminal that does not tell it. [graphics] and [placeholders]: its answers to the two graphics
  /// questions, or null. [tmux]: whether tmux stands between, and lets den talk to the terminal.
  FakeTerminal({this.name, this.graphics, this.placeholders, this.tmux, this.cell = (10, 20)});

  /// Ghostty 1.4.0, which does not know the question for placeholders.
  FakeTerminal.ghostty() : this(name: 'ghostty 1.4.0', graphics: 'OK', placeholders: 'i=32;EINVAL: invalid action');

  final String? name;
  final String? graphics;
  final String? placeholders;
  final ({bool passthrough})? tmux;

  /// The width and height of a cell in pixels.
  (int, int) cell;

  late final images = TerminalImages(asks: true);
  late final backend = DenBackend(this, null, images);

  final _input = StreamController<List<int>>(sync: true);
  final _resizes = StreamController<Size>(sync: true);

  /// The keys that den got.
  final keys = <String>[];

  /// All that den wrote.
  final written = StringBuffer();

  /// Lets den ask, as at its start.
  Future<void> start() async {
    backend.inputStream!.map(latin1.decode).listen(keys.add);
    backend.resizeStream!.listen((_) {});
    backend.enableRawMode();
    await settle();
  }

  /// Lets den and the terminal talk until nothing is left to say.
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 1));

  void type(String text) => _input.add(latin1.encode(text));

  void resize() => _resizes.add(const Size(80, 25));

  /// The graphics commands that reached the terminal since the last call, after the next frame of den: the keys of
  /// each, and its data.
  List<({Map<String, String> keys, String data})> commands() {
    backend.writeRaw('\x1b[1;1H');
    final text = _outside('$written');
    written.clear();
    return [
      for (final command in RegExp('\x1b_G([^;\x1b]*);?([^\x1b]*)\x1b\\\\').allMatches(text))
        (
          keys: {for (final pair in command[1]!.split(',')) pair.split('=').first: pair.split('=').last},
          data: command[2]!,
        ),
    ];
  }

  static final _wrapped = RegExp('\x1bPtmux;((?:\x1b\x1b|[^\x1b])*)\x1b\\\\');

  /// What of [text] reaches the terminal.
  String _outside(String text) {
    final tmux = this.tmux;
    if (tmux == null) return text;
    if (!tmux.passthrough) return '';
    return _wrapped.allMatches(text).map((m) => m[1]!.replaceAll('\x1b\x1b', '\x1b')).join();
  }

  @override
  void writeRaw(String data) {
    written.write(data);
    final answers = StringBuffer();
    if (tmux != null && data.replaceAll(_wrapped, '').contains('\x1b[>q')) answers.write('\x1bP>|tmux 3.8\x1b\\');
    final text = _outside(data);
    if (name != null && text.contains('\x1b[>q')) answers.write('\x1bP>|$name\x1b\\');
    if (graphics != null && text.contains('i=31,')) answers.write('\x1b_Gi=31;$graphics\x1b\\');
    if (placeholders != null && text.contains('i=32,')) answers.write('\x1b_G$placeholders\x1b\\');
    if (data.contains('\x1b[16t')) answers.write('\x1b[6;${cell.$2};${cell.$1}t');
    if (answers.isNotEmpty) scheduleMicrotask(() => type('$answers'));
  }

  @override
  Stream<List<int>> get inputStream => _input.stream;
  @override
  Stream<Size> get resizeStream => _resizes.stream;
  @override
  void enableRawMode() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
