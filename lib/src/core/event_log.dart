import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// One line of the event log.
typedef Entry = Map<String, Object?>;

/// Entry types of milestone 1.
abstract final class EntryType {
  static const sessionStart = 'session_start';
  static const user = 'user';
  static const assistant = 'assistant';
  static const toolCall = 'tool_call';
  static const toolResult = 'tool_result';
  static const compact = 'compact';
  static const error = 'error';
}

/// Append-only JSONL log of one session. Each entry has `id`, `parent`,
/// `type`, `ts` (UTC ISO 8601) and `data`. The leaf is the last entry.
class EventLog {
  final String sessionId;
  final File file;
  final List<Entry> _entries = [];
  final RandomAccessFile _sink;

  EventLog._(this.sessionId, this.file, this._sink);

  /// Creates a new session file in `<dataDir>/sessions/`.
  static EventLog create(String dataDir) {
    final now = DateTime.now().toUtc();
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final sessionId = '$stamp-${_randomId()}';
    final file = File('$dataDir${Platform.pathSeparator}sessions${Platform.pathSeparator}$sessionId.jsonl');
    file.parent.createSync(recursive: true);
    return EventLog._(sessionId, file, file.openSync(mode: FileMode.append));
  }

  List<Entry> get entries => List.unmodifiable(_entries);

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

final _random = Random.secure();

String _randomId() => List.generate(6, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
