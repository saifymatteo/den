import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:nocterm/nocterm.dart' show ChangeNotifier;

import 'picture.dart';
import 'placeholder_marks.dart';

/// The images that the terminal has, and whether it can draw them in the text (ADR 0043).
///
/// den sends an image once. Then text stands for it: placeholders, each with its row and column of the image
/// ([cellText]). The terminal draws the image there, so it scrolls and is cut as text is.
///
/// The backend gives this the input ([takeAnswers]) and takes the commands for each frame ([takeCommands]).
class TerminalImages extends ChangeNotifier {
  /// [asks]: whether to ask the terminal at all. No terminal on Windows draws placeholders.
  TerminalImages({bool? asks}) : _asks = asks ?? !Platform.isWindows;

  final bool _asks;
  final files = PictureFiles();

  /// Whether the terminal draws placeholders. False until it answered.
  bool get draws => _draws;
  var _draws = false;

  /// The size of a cell in pixels, and a common one until the terminal told it.
  ({int width, int height}) get cell => _cell;
  var _cell = (width: 10, height: 20);

  // --- What the terminal can do ---------------------------------------------------------------------------------

  void Function(String text) _write = (_) {};

  /// The name of the terminal. Inside tmux, that of the terminal around it.
  String? _name;
  var _inTmux = false;
  var _hasGraphics = false;
  var _hasPlaceholders = false;

  static const _askName = '\x1b[>q';
  static const _askCell = '\x1b[16t';

  /// Asks the terminal, which answers through [takeAnswers].
  ///
  /// The first question is only for the name. Terminal.app shows each graphics command as text, also a question, but it
  /// does not tell its name. So den sends graphics commands only after the answer.
  void start(void Function(String text) write) {
    _write = write;
    if (_asks) _write(_askName);
  }

  /// The cells can have another size after the window changed.
  void resized() {
    if (_draws) _write(_askCell);
  }

  /// The answers: to a graphics command, the name, and the height and width of a cell.
  static final _answer = RegExp('\x1b_G([^\x1b]*)\x1b\\\\|\x1bP>\\|([^\x1b]*)\x1b\\\\|\x1b\\[6;(\\d+);(\\d+)t');

  /// An answer whose end is not there yet.
  static final _cutAnswer = RegExp('(?:\x1b_G|\x1bP>\\|)[^\x1b]*\x1b?\$');
  static const _longestAnswer = 200;
  var _cut = const <int>[];

  /// [bytes] of the input without the answers of the terminal, which are no keys.
  List<int> takeAnswers(List<int> bytes) {
    if (_cut.isEmpty && !bytes.contains(0x1b)) return bytes;
    // Latin-1 maps each byte to one character and back.
    final text = latin1.decode([..._cut, ...bytes]);
    _cut = const [];
    final rest = text.replaceAllMapped(_answer, (answer) {
      if (answer[1] case final graphics?) _takeGraphics(graphics);
      if (answer[2] case final name?) _takeName(name);
      if (answer[3] case final height?) _takeCell(int.parse(answer[4]!), int.parse(height));
      return '';
    });
    final cut = _cutAnswer.firstMatch(rest);
    if (cut == null || rest.length - cut.start > _longestAnswer) return latin1.encode(rest);
    _cut = latin1.encode(cut[0]!);
    return latin1.encode(rest.substring(0, cut.start));
  }

  void _takeName(String name) {
    if (name.startsWith('tmux')) {
      // tmux answers for itself. The terminal around it gets the question only with `allow-passthrough on`.
      if (_inTmux) return;
      _inTmux = true;
      return _write(_through(_askName));
    }
    if (_name != null) return;
    _name = name;
    _write(_command('i=31,s=1,v=1,a=q,t=d,f=24', 'AAAA') + _command('a=q,i=32,e=T,U=1'));
  }

  /// [answer] is `<keys>;OK`, or an error in place of `OK`. Ghostty and older versions of kitty do not know the question
  /// for placeholders, so their name counts.
  void _takeGraphics(String answer) {
    if (_draws || !answer.endsWith(';OK')) return;
    final keys = answer.split(';').first.split(',');
    if (keys.contains('i=31')) _hasGraphics = true;
    if (keys.contains('i=32') && keys.contains('U=1')) _hasPlaceholders = true;
    _draws = _hasGraphics && (_hasPlaceholders || _isKnown(_name ?? ''));
    if (!_draws) return;
    _write(_askCell);
    notifyListeners();
  }

  static bool _isKnown(String name) {
    if (name.toLowerCase().startsWith('ghostty')) return true;
    final kitty = RegExp(r'^kitty\(0\.(\d+)').firstMatch(name);
    return kitty != null && int.parse(kitty[1]!) >= 28;
  }

  void _takeCell(int width, int height) {
    if (width == 0 || height == 0 || _cell == (width: width, height: height)) return;
    _cell = (width: width, height: height);
    notifyListeners();
  }

  // --- What the terminal has ------------------------------------------------------------------------------------

  /// By the picture and the place where it shows: a terminal draws an image in one size only.
  final _sent = <(Picture, String), _SentImage>{};

  /// Counts the frames, to know which image was not on the screen for the longest time.
  var _frame = 0;

  /// About 240 MB in the terminal. Ghostty keeps 320 MB, and then drops images by itself.
  static const _mostPixels = 60000000;

  /// What goes out before the next frame, and what belongs to it.
  final _uploads = StringBuffer();
  final _changes = StringBuffer();
  var _closed = false;

  /// Makes the terminal ready to draw [picture] with [columns] and [rows], and returns the id for [cellText] and
  /// [colorOf]. Call it for each frame that shows the image. [place] is as in `ImageView`.
  int show(Picture picture, String place, int columns, int rows) {
    final sent = _sent[(picture, place)] ??= _upload(picture);
    sent.frame = _frame;
    if (sent.size != (columns, rows)) {
      // Of two sizes, Ghostty can take the old one.
      if (sent.size != null) _changes.write(_command('a=d,d=i,i=${sent.id},q=2'));
      _changes.write(_command('a=p,U=1,i=${sent.id},c=$columns,r=$rows,q=2'));
      sent.size = (columns, rows);
    }
    return sent.id;
  }

  _SentImage _upload(Picture picture) {
    _makeRoom(picture.pixels);
    final id = _freeId();
    const chunk = 4096;
    final data = picture.data;
    for (var at = 0; at < data.length; at += chunk) {
      final end = min(at + chunk, data.length);
      final keys = at == 0 ? 'a=t,f=100,i=$id,q=2,' : '';
      _uploads.write(_command('${keys}m=${end < data.length ? 1 : 0}', data.substring(at, end)));
    }
    return _SentImage(id, picture.pixels);
  }

  /// Deletes images that are not on the screen, until [pixels] more fit.
  void _makeRoom(int pixels) {
    var all = _sent.values.fold(pixels, (sum, image) => sum + image.pixels);
    final hidden = _sent.entries.where((e) => e.value.frame < _frame).toList()
      ..sort((a, b) => a.value.frame.compareTo(b.value.frame));
    for (final MapEntry(:key, value: image) in hidden) {
      if (all <= _mostPixels) return;
      _sent.remove(key);
      _uploads.write(_deletion(image));
      all -= image.pixels;
    }
  }

  static final _random = Random();

  /// The low 8 bits go into one of the 256 colors, which no terminal and no tmux changes. The first 16 have other codes
  /// too. The high 8 bits go into the third mark. Another program in the same terminal can have images too, so the id is
  /// random.
  int _freeId() {
    while (true) {
      final id = (1 + _random.nextInt(255)) << 24 | (16 + _random.nextInt(240));
      if (_sent.values.every((image) => image.id != id)) return id;
    }
  }

  /// The text of the cell at [row] and [column] of the image [id].
  static String cellText(int id, int row, int column) =>
      '\u{10EEEE}${placeholderMarks[row]}${placeholderMarks[column]}${placeholderMarks[id >> 24]}';

  /// The place in the 256 colors that the text of the image [id] must have.
  static int colorOf(int id) => id & 0xff;

  /// Deletes all images, as for another session.
  void clear() {
    files.clear();
    _sent.values.map(_deletion).forEach(_changes.write);
    _sent.clear();
  }

  /// The commands since the last frame: those that go out [before] it, and those [within] it, which change what is on
  /// the screen. [leaving]: den leaves the screen, so its images go. Nobody else deletes the image of a placeholder.
  ({String before, String within}) takeCommands({bool leaving = false}) {
    _frame++;
    if (leaving) clear();
    final commands = _closed ? (before: '', within: '') : (before: '$_uploads', within: '$_changes');
    _closed |= leaving;
    _uploads.clear();
    _changes.clear();
    return commands;
  }

  String _deletion(_SentImage image) => _command('a=d,d=I,i=${image.id},q=2');

  /// A graphics command. `q=2` in [keys] means that the terminal does not answer it.
  String _command(String keys, [String data = '']) {
    final command = '\x1b_G$keys${data.isEmpty ? '' : ';$data'}\x1b\\';
    return _inTmux ? _through(command) : command;
  }

  /// [text] for the terminal around tmux.
  static String _through(String text) => '\x1bPtmux;${text.replaceAll('\x1b', '\x1b\x1b')}\x1b\\';
}

class _SentImage {
  _SentImage(this.id, this.pixels);
  final int id;
  final int pixels;

  /// The columns and rows that the terminal knows.
  (int, int)? size;

  /// The last frame that showed it.
  var frame = 0;
}
