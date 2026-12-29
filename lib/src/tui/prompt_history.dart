import 'dart:convert';
import 'dart:io';

import '../core/confine.dart';

/// The prompts a user sent in one working directory, oldest first. The TUI
/// browses them with Up and Down. They are not part of the event log.
class PromptHistory {
  PromptHistory._(this._file, this.prompts);

  /// A history kept in memory only.
  PromptHistory.memory() : this._(null, []);

  /// The history of [cwd] in [dataDir]: `<dataDir>/prompts/<historyKey>.jsonl`,
  /// one JSON string per line. A missing file is an empty history; a bad line
  /// is skipped.
  factory PromptHistory.open(String dataDir, String cwd) {
    final key = historyKey(absolutePath(cwd), windows: Platform.isWindows);
    final file = File('$dataDir${Platform.pathSeparator}prompts${Platform.pathSeparator}$key.jsonl');
    final prompts = <String>[];
    if (file.existsSync()) {
      for (final line in file.readAsLinesSync()) {
        if (_decode(line) case final String prompt) prompts.add(prompt);
      }
    }
    return PromptHistory._(file, prompts);
  }

  final File? _file;
  final List<String> prompts;

  /// Adds [prompt] and appends it to the file, unless it repeats the last one.
  /// A file error loses only the history line, never the prompt.
  void add(String prompt) {
    if (prompts.lastOrNull == prompt) return;
    prompts.add(prompt);
    final file = _file;
    if (file == null) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('${jsonEncode(prompt)}\n', mode: FileMode.append, flush: true);
    } on FileSystemException {
      // The prompt still reaches the core; only the history misses it.
    }
  }

  static Object? _decode(String line) {
    try {
      return jsonDecode(line);
    } on FormatException {
      return null;
    }
  }
}

/// A file name for the absolute path [cwd]: 16 hex digits of the 64-bit
/// FNV-1a hash of its [comparablePath].
String historyKey(String cwd, {required bool windows}) {
  var hash = 0xcbf29ce484222325;
  for (final byte in utf8.encode(comparablePath(cwd, windows: windows))) {
    hash = (hash ^ byte) * 0x100000001b3;
  }
  String half(int bits) => bits.toRadixString(16).padLeft(8, '0');
  return half((hash >> 32) & 0xffffffff) + half(hash & 0xffffffff);
}
