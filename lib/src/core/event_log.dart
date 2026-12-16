import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// One line of the event log.
typedef Entry = Map<String, Object?>;

/// Entry types. A `name` entry `{name}` names the session; the latest wins.
abstract final class EntryType {
  static const name = 'name';
  static const sessionStart = 'session_start';
  static const user = 'user';
  static const assistant = 'assistant';
  static const toolCall = 'tool_call';
  static const toolResult = 'tool_result';
  static const compact = 'compact';
  static const error = 'error';

  /// A change of provider, model or thinking level: `{provider, model, level}`.
  static const model = 'model';
}

/// Append-only JSONL log of one session. Each entry has `id`, `parent`,
/// `type`, `ts` (UTC ISO 8601) and `data`. The leaf is the last entry.
class EventLog {
  final String sessionId;
  final File file;
  final List<Entry> _entries = [];
  final RandomAccessFile _sink;

  /// Problems found while loading an existing log, for clients to show.
  final List<String> warnings = [];

  EventLog._(this.sessionId, this.file, this._sink);

  /// Creates a new session file in `<dataDir>/sessions/`.
  static EventLog create(String dataDir) {
    final now = DateTime.now().toUtc();
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final sessionId = '$stamp-${_randomId()}';
    final file = _sessionFile(dataDir, sessionId);
    file.parent.createSync(recursive: true);
    return EventLog._(sessionId, file, file.openSync(mode: FileMode.append));
  }

  /// Opens an existing session to append to it. [session] is a session id or
  /// a path to a log file. A line that is not a JSON entry (for example a
  /// line cut by a crash) is skipped with a warning.
  static EventLog open(String dataDir, String session) {
    final file = File(session).existsSync() ? File(session) : _sessionFile(dataDir, session);
    if (!file.existsSync()) throw StateError('no session "$session" in ${file.parent.path}');
    final text = file.readAsStringSync();
    final sessionId = file.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');
    final log = EventLog._(sessionId, file, file.openSync(mode: FileMode.append));
    // End a cut line, so the next entry starts on a line of its own.
    if (text.isNotEmpty && !text.endsWith('\n')) log._sink.writeStringSync('\n');
    for (final (i, line) in const LineSplitter().convert(text).indexed) {
      if (line.trim().isEmpty) continue;
      final entry = _decode(line);
      if (entry == null) {
        log.warnings.add('${file.path}: line ${i + 1} is not a valid entry; skipped');
      } else {
        log._entries.add(entry);
      }
    }
    return log;
  }

  /// The id of the newest session that started in [cwd], or null.
  static String? latest(String dataDir, String cwd) {
    final dir = Directory('$dataDir${Platform.pathSeparator}sessions');
    if (!dir.existsSync()) return null;
    // File names start with the UTC start time, so name order is start order.
    final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl')).toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (final file in files) {
      final first = file.readAsLinesSync().firstOrNull;
      final data = first == null ? null : _decode(first)?['data'];
      if (data is Map && data['cwd'] == cwd) return file.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');
    }
    return null;
  }

  List<Entry> get entries => List.unmodifiable(_entries);

  /// The session name: the data of the latest `name` entry, or null.
  String? get name {
    final entry = _entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => const {'data': {}});
    return (entry['data'] as Map)['name'] as String?;
  }

  String? get leaf => _entries.isEmpty ? null : _entries.last['id'] as String;

  /// Appends one entry under the current leaf and flushes it to disk.
  Entry append(String type, Map<String, Object?> data) {
    final entry = <String, Object?>{
      'id': _randomId(),
      'parent': leaf,
      'type': type,
      'ts': DateTime.now().toUtc().toIso8601String(),
      'data': data,
    };
    _sink
      ..writeStringSync('${jsonEncode(entry)}\n')
      ..flushSync();
    _entries.add(entry);
    return entry;
  }

  void close() => _sink.closeSync();
}

File _sessionFile(String dataDir, String sessionId) =>
    File('$dataDir${Platform.pathSeparator}sessions${Platform.pathSeparator}$sessionId.jsonl');

Entry? _decode(String line) {
  try {
    final value = jsonDecode(line);
    return value is Map<String, Object?> && value['id'] is String && value['type'] is String ? value : null;
  } on FormatException {
    return null;
  }
}

final _random = Random.secure();

String _randomId() => List.generate(6, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
