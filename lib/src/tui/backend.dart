import 'dart:convert';
import 'dart:io';

import 'package:nocterm/nocterm.dart';

/// The stdio backend, with three input fixes.
///
/// Ctrl+J: a terminal without extended keys (tmux by default) sends Ctrl+J as
/// a bare line feed, and Nocterm 0.9.0 reads that byte as Enter.
///
/// 1. Raw mode also turns off `icrnl`, so Enter reaches den as a carriage
///    return and not as a line feed. Dart's `lineMode` leaves `icrnl` on.
/// 2. A lone line feed is then Ctrl+J. This backend passes it on as the kitty
///    sequence of Ctrl+J, so Ctrl+J adds a line.
///
/// Enter after a burst (#62): Nocterm turns all keys of one read into one
/// paste, Enter included, so `text` + Enter in one read added a line. Outside
/// a bracketed paste, each carriage return becomes a read of its own.
///
/// Ctrl+End (#70): Nocterm does not know its sequence, so this backend passes
/// it on as the kitty sequence of the keypad End key ([ctrlEnd]).
///
/// Alt+Backspace: terminals without extended keys send ESC DEL, which
/// Nocterm reads as Escape. This backend passes it on as the kitty sequence.
///
/// Windows input already gives a carriage return for Enter.
class DenBackend implements TerminalBackend {
  /// [stty] runs `stty <args>` on the terminal and returns its output, or
  /// null on failure. It is null when there is no terminal to set (Windows,
  /// piped stdin); tests pass a fake.
  DenBackend([TerminalBackend? inner, String? Function(String args)? stty])
    : _inner = inner ?? StdioBackend(),
      _stty = stty ?? (Platform.isWindows || !stdin.hasTerminal ? null : _runStty);

  final TerminalBackend _inner;
  final String? Function(String args)? _stty;

  /// Ctrl+J as a kitty keyboard sequence: key 106 (`j`), modifier 5 (Ctrl).
  static const _ctrlJ = [0x1b, 0x5b, 0x31, 0x30, 0x36, 0x3b, 0x35, 0x75];

  /// Ctrl+End as terminals send it, and as a kitty sequence: key 57424
  /// (keypad End), modifier 5 (Ctrl).
  static final _ctrlEndIn = ascii.encode('\x1b[1;5F');
  static final _ctrlEndOut = ascii.encode('\x1b[57424;5u');

  /// Alt+Backspace as old terminals send it, and as a kitty sequence: key
  /// 127, modifier 3 (Alt).
  static const _altBackspaceIn = [0x1b, 0x7f];
  static final _altBackspaceOut = ascii.encode('\x1b[127;3u');

  /// The key Nocterm reports for Ctrl+End.
  static const ctrlEnd = LogicalKey(57424, 'end');

  /// A read of exactly one line feed is a key press. A paste comes as one
  /// longer read, so its line feeds stay as they are.
  @override
  Stream<List<int>>? get inputStream => _inner.inputStream?.expand((bytes) {
    if (bytes.length == 1 && bytes[0] == 0x0a) return [_ctrlJ];
    if (bytes.length == _ctrlEndIn.length && _startsWith(bytes, 0, _ctrlEndIn)) return [_ctrlEndOut];
    if (bytes.length == 2 && _startsWith(bytes, 0, _altBackspaceIn)) return [_altBackspaceOut];
    return _splitEnter(bytes);
  });

  /// True between `ESC[200~` and `ESC[201~`: a carriage return there is text.
  bool _inPaste = false;

  static final _pasteStart = ascii.encode('\x1b[200~');
  static final _pasteEnd = ascii.encode('\x1b[201~');

  /// [bytes] as reads, with each carriage return outside a bracketed paste
  /// in a read of its own, so Nocterm reads it as Enter. A CR byte is never
  /// part of an escape sequence, so a split cannot cut one.
  List<List<int>> _splitEnter(List<int> bytes) {
    final reads = <List<int>>[];
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (_startsWith(bytes, i, _pasteStart)) _inPaste = true;
      if (_startsWith(bytes, i, _pasteEnd)) _inPaste = false;
      if (bytes[i] != 0x0d || _inPaste || bytes.length == 1) continue;
      if (i > start) reads.add(bytes.sublist(start, i));
      reads.add(const [0x0d]);
      start = i + 1;
    }
    if (start < bytes.length) reads.add(start == 0 ? bytes : bytes.sublist(start));
    return reads;
  }

  static bool _startsWith(List<int> bytes, int at, List<int> prefix) {
    if (at + prefix.length > bytes.length) return false;
    for (var j = 0; j < prefix.length; j++) {
      if (bytes[at + j] != prefix[j]) return false;
    }
    return true;
  }

  @override
  void writeRaw(String data) => _inner.writeRaw(data);
  @override
  Size getSize() => _inner.getSize();
  @override
  bool get supportsSize => _inner.supportsSize;
  @override
  Stream<Size>? get resizeStream => _inner.resizeStream;

  /// Only SIGINT: Nocterm turns it into Ctrl+C, which clears the input first.
  /// SIGTERM must exit at once, so the CLI handles it (see `_tui`).
  @override
  Stream<void>? get shutdownStream => Platform.isWindows ? _inner.shutdownStream : ProcessSignal.sigint.watch();

  /// The tty settings before raw mode, from `stty -g`; null when not saved.
  String? _saved;

  @override
  void enableRawMode() {
    _inner.enableRawMode();
    final stty = _stty;
    if (stty == null || _saved != null) return;
    final saved = stty('-g');
    if (saved == null || saved.isEmpty) return;
    _saved = saved;
    stty('-icrnl');
  }

  /// Restores the saved settings once. It does not touch stdin, which can be
  /// closed at shutdown.
  @override
  void disableRawMode() {
    _inner.disableRawMode();
    final saved = _saved;
    _saved = null;
    if (saved != null) _stty?.call(saved);
  }

  /// Runs `stty <args>` on the tty (Linux and macOS) and returns its output.
  static String? _runStty(String args) {
    try {
      final result = Process.runSync('sh', ['-c', 'stty $args < /dev/tty']);
      return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
    } on ProcessException {
      // No sh or stty: Ctrl+J then sends, as in Nocterm alone.
      return null;
    }
  }

  @override
  bool get isAvailable => _inner.isAvailable;
  @override
  void requestExit([int exitCode = 0]) => _inner.requestExit(exitCode);
  @override
  void notifySizeChanged(Size newSize) => _inner.notifySizeChanged(newSize);
  @override
  void dispose() => _inner.dispose();
}
