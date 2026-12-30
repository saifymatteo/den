import 'dart:async';
import 'dart:io';

import '../core/confine.dart';
import 'prompt_history.dart' show historyKey;

/// The unsent text of the input, kept on disk like an unsaved editor tab: after a quit or a crash the next den in
/// the same directory puts it back. One draft per working directory; of two dens there, the last one typed in wins.
class PromptDraft {
  PromptDraft._(this._file);

  /// A draft that is not kept.
  PromptDraft.memory() : this._(null);

  /// The draft of [cwd] in [dataDir]: `<dataDir>/drafts/<historyKey>.txt`.
  factory PromptDraft.open(String dataDir, String cwd) {
    final key = historyKey(absolutePath(cwd), windows: Platform.isWindows);
    return PromptDraft._(File('$dataDir${Platform.pathSeparator}drafts${Platform.pathSeparator}$key.txt'));
  }

  /// How long the typing pauses before a save. A hard kill loses at most this much.
  static const pause = Duration(milliseconds: 300);

  final File? _file;

  /// Called after each save, when [saved] or [problem] can have changed.
  void Function()? onSaved;

  /// Whether the draft of this den is on disk.
  bool get saved => _onDisk.isNotEmpty;

  /// Why the last save failed; null when it did not.
  String? get problem => _problem;
  String? _problem;

  /// What this den last read or wrote; empty when there is no draft.
  String _onDisk = '';
  String _text = '';
  Timer? _timer;

  /// Whether this den made the directory private.
  bool _private = false;

  /// The draft that an earlier den left, or an empty text.
  String load() {
    try {
      _onDisk = _file != null && _file.existsSync() ? _file.readAsStringSync() : '';
    } on FileSystemException {
      _onDisk = '';
    }
    return _text = _onDisk;
  }

  /// The input now has [text]. Saves it after a [pause], but at once when it is empty: a sent prompt must not
  /// come back.
  void typed(String text) {
    if (_file == null || text == _text) return;
    _text = text;
    _timer?.cancel();
    text.trim().isEmpty ? save() : _timer = Timer(pause, save);
  }

  /// Saves the text now. Without text it removes the file.
  void save() {
    _timer?.cancel();
    final file = _file;
    final text = _text.trim().isEmpty ? '' : _text;
    if (file == null || text == _onDisk && _problem == null) return;
    try {
      text.isEmpty ? _remove(file) : _write(file, text);
      _onDisk = text;
      _problem = null;
    } on FileSystemException catch (e) {
      _problem = e.osError?.message ?? e.message;
    }
    onSaved?.call();
  }

  static void _remove(File file) {
    if (file.existsSync()) file.deleteSync();
  }

  /// Writes in one step: a kill in between leaves the draft before.
  void _write(File file, String text) {
    final dir = file.parent..createSync(recursive: true);
    if (!_private) {
      _private = true;
      // Only the user can read a draft. Windows protects the home directory itself.
      try {
        if (!Platform.isWindows) Process.runSync('chmod', ['700', dir.path]);
      } on ProcessException {
        // No chmod on PATH.
      }
    }
    File('${file.path}.new-$pid')
      ..writeAsStringSync(text, flush: true)
      ..renameSync(file.path);
  }
}
