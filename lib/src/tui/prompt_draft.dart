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

  /// When the text of this den changed; null when that is saved, or when nobody typed.
  DateTime? _edited;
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
    _edited = DateTime.now();
    _timer?.cancel();
    text.trim().isEmpty ? save() : _timer = Timer(pause, _saveUnlessOlder);
  }

  /// Another den can have saved a later text during the [pause]; that one stays.
  void _saveUnlessOlder() {
    final onDisk = _file!.statSync();
    if (onDisk.type != FileSystemEntityType.notFound && onDisk.modified.isAfter(_edited!)) {
      _edited = null;
      _onDisk = '';
      return onSaved?.call();
    }
    save();
  }

  /// Saves the text now, if it changed or with [force]. Without text it removes the file, but not the draft of
  /// another den.
  void save({bool force = false}) {
    _timer?.cancel();
    final file = _file;
    final text = _text.trim().isEmpty ? '' : _text;
    if (file == null || _edited == null && !force) return;
    try {
      text.isEmpty ? _remove(file) : _write(file, text);
      _onDisk = text;
      _problem = null;
      _edited = null;
    } on FileSystemException catch (e) {
      _problem = e.osError?.message ?? e.message;
    }
    onSaved?.call();
  }

  void _remove(File file) {
    if (_onDisk.isNotEmpty && file.existsSync() && file.readAsStringSync() == _onDisk) file.deleteSync();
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
      // The order of the edits counts, not that of the saves.
      ..setLastModifiedSync(_edited ?? DateTime.now())
      ..renameSync(file.path);
  }
}
