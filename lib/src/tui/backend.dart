import 'dart:convert';
import 'dart:io';

import 'package:nocterm/nocterm.dart';

import '../lua/ffi.dart' show den_own_session;
import 'link.dart' show closeLinks;
import 'terminal_images.dart';

/// The stdio backend, with input fixes, and frames that show at once ([writeRaw]).
///
/// Ctrl+J: a terminal without extended keys (tmux by default) sends Ctrl+J as
/// a bare line feed, and Nocterm 0.9.0 reads that byte as Enter.
///
/// 1. Raw mode also turns off `icrnl`, so Enter reaches den as a carriage
///    return and not as a line feed. Dart's `lineMode` leaves `icrnl` on.
/// 2. A lone line feed is then Ctrl+J. This backend passes it on as the kitty
///    sequence of Ctrl+J, so Ctrl+J adds a line.
///
/// Ctrl+O and Ctrl+V: raw mode also turns off `iexten`. With it, the terminal driver keeps these keys for itself
/// (Ctrl+O on macOS, Ctrl+V on Linux and macOS), so they never reach den. Only a terminal with the kitty keyboard
/// protocol sends them in a form that the driver does not know.
///
/// Enter after a burst (#62): Nocterm turns all keys of one read into one
/// paste, Enter included, so `text` + Enter in one read added a line. Outside
/// a bracketed paste, each carriage return becomes a read of its own.
///
/// Ctrl+Home and Ctrl+End (#70): Nocterm does not know their sequences, so this
/// backend passes them on as the kitty sequences of the keypad keys
/// ([ctrlHome], [ctrlEnd]).
///
/// Alt+Backspace: terminals without extended keys send ESC DEL, which
/// Nocterm reads as Escape. This backend passes it on as the kitty sequence.
///
/// Wheel: Nocterm knows only the plain wheel codes 64 and 65. It reads a
/// sideways scroll, or a scroll with Shift, Alt or Ctrl, as a button press
/// with no release, and the mouse then selects text until a click. This
/// backend drops sideways scrolls and takes the modifiers off the others.
///
/// Windows input already gives a carriage return for Enter.
///
/// Images: [TerminalImages] says what to send, and gets the answers of the terminal.
class DenBackend implements TerminalBackend {
  /// [stty] runs `stty <args>` on the terminal and returns its output, or
  /// null on failure. It is null when there is no terminal to set (Windows,
  /// piped stdin); tests pass a fake.
  DenBackend([TerminalBackend? inner, String? Function(String args)? stty, TerminalImages? images])
    : _inner = inner ?? StdioBackend(),
      _images = images ?? TerminalImages(asks: false),
      _stty = stty ?? (Platform.isWindows || !stdin.hasTerminal ? null : _runStty);

  final TerminalBackend _inner;
  final String? Function(String args)? _stty;
  final TerminalImages _images;

  /// Ctrl+J as a kitty keyboard sequence: key 106 (`j`), modifier 5 (Ctrl).
  static const _ctrlJ = [0x1b, 0x5b, 0x31, 0x30, 0x36, 0x3b, 0x35, 0x75];

  /// Ctrl+Home and Ctrl+End as terminals send them, and as kitty sequences:
  /// keys 57423 and 57424 (keypad Home and End), modifier 5 (Ctrl).
  static final _ctrlHomeIn = ascii.encode('\x1b[1;5H');
  static final _ctrlHomeOut = ascii.encode('\x1b[57423;5u');
  static final _ctrlEndIn = ascii.encode('\x1b[1;5F');
  static final _ctrlEndOut = ascii.encode('\x1b[57424;5u');

  /// Alt+Backspace as old terminals send it, and as a kitty sequence: key
  /// 127, modifier 3 (Alt).
  static const _altBackspaceIn = [0x1b, 0x7f];
  static final _altBackspaceOut = ascii.encode('\x1b[127;3u');

  /// F1 to F4 as a terminal with the kitty keyboard protocol sends them, and in the only form that Nocterm reads.
  static const _functionKeys = {'\x1b[P': '\x1bOP', '\x1b[Q': '\x1bOQ', '\x1b[13~': '\x1bOR', '\x1b[S': '\x1bOS'};

  /// The keys Nocterm reports for Ctrl+Home and Ctrl+End.
  static const ctrlHome = LogicalKey(57423, 'home');
  static const ctrlEnd = LogicalKey(57424, 'end');

  /// A read of exactly one line feed is a key press. A paste comes as one
  /// longer read, so its line feeds stay as they are.
  @override
  Stream<List<int>>? get inputStream => _inner.inputStream?.map(_images.takeAnswers).map(_plainWheel).expand((bytes) {
    if (bytes.isEmpty) return const [];
    if (bytes.length == 1 && bytes[0] == 0x0a) return [_ctrlJ];
    if (bytes.length == _ctrlHomeIn.length && _startsWith(bytes, 0, _ctrlHomeIn)) return [_ctrlHomeOut];
    if (bytes.length == _ctrlEndIn.length && _startsWith(bytes, 0, _ctrlEndIn)) return [_ctrlEndOut];
    if (bytes.length == 2 && _startsWith(bytes, 0, _altBackspaceIn)) return [_altBackspaceOut];
    if (_functionKeys[latin1.decode(bytes)] case final plain?) return [ascii.encode(plain)];
    return _splitEnter(bytes);
  });

  /// An SGR mouse report: `ESC [ < code ; x ; y`, then `M` or `m`.
  static final _mouse = RegExp('\x1b\\[<(\\d+)(;\\d+;\\d+[Mm])');

  /// [bytes] with each wheel report as plain up (64) or down (65), and without sideways ones (66, 67).
  static List<int> _plainWheel(List<int> bytes) {
    if (!bytes.contains(0x1b)) return bytes;
    // Latin-1 maps each byte to one character and back.
    final plain = latin1.decode(bytes).replaceAllMapped(_mouse, (report) {
      final code = int.parse(report[1]!);
      const modifiers = 4 | 8 | 16; // Shift, Alt, Ctrl
      final button = code & ~modifiers;
      return switch (button) {
        64 || 65 => '\x1b[<$button${report[2]}',
        66 || 67 => '',
        _ => report[0]!,
      };
    });
    return latin1.encode(plain);
  }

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

  static final _cursorMove = RegExp('\x1b\\[\\d+;\\d+H');

  /// A frame moves the cursor to each cell that changed, and then back to the input. Synchronized output (mode 2026)
  /// lets the terminal show it only when it is complete, so no cursor and no cursor shader jumps around. A terminal
  /// without it ignores the mode. The links of a frame get their ends here ([closeLinks]).
  ///
  /// The data of an image goes out before the frame that shows it: it can take longer than a terminal waits for the end
  /// of a frame.
  @override
  void writeRaw(String data) {
    final (:before, :within) = _images.takeCommands(leaving: data.contains(_leaveScreen));
    final frame = '$within${closeLinks(data)}';
    _inner.writeRaw(_cursorMove.hasMatch(frame) ? '$before\x1b[?2026h$frame\x1b[?2026l' : '$before$frame');
  }

  /// Nocterm writes it last, also after a signal.
  static const _leaveScreen = '\x1b[?1049l';

  @override
  Size getSize() => _inner.getSize();
  @override
  bool get supportsSize => _inner.supportsSize;
  @override
  Stream<Size>? get resizeStream => _inner.resizeStream?.map((size) {
    _images.resized();
    return size;
  });

  /// Only SIGINT: Nocterm turns it into Ctrl+C, which clears the input first.
  /// SIGTERM must exit at once, so the CLI handles it (see `_tui`).
  @override
  Stream<void>? get shutdownStream => Platform.isWindows ? _inner.shutdownStream : ProcessSignal.sigint.watch();

  /// The tty settings before raw mode, from `stty -g`; null when not saved.
  String? _saved;

  @override
  void enableRawMode() {
    _inner.enableRawMode();
    _saveSettings();
    // Only now: before raw mode, the terminal driver would show the answer.
    _images.start(_inner.writeRaw);
  }

  void _saveSettings() {
    final stty = _stty;
    if (stty == null || _saved != null) return;
    final saved = stty('-g');
    if (saved == null || saved.isEmpty) return;
    _saved = saved;
    stty('-icrnl -iexten');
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
    // stty needs the terminal of den, which other children do not get.
    final ownSession = den_own_session(0);
    try {
      final result = Process.runSync('sh', ['-c', 'stty $args < /dev/tty']);
      return result.exitCode == 0 ? '${result.stdout}'.trim() : null;
    } on ProcessException {
      // No sh or stty: Ctrl+J then sends, as in Nocterm alone.
      return null;
    } finally {
      den_own_session(ownSession);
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
