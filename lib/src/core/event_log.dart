import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'confine.dart';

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

  /// `{message, ends_turn}`. ends_turn: true when a turn failed or was cancelled; else it is not there.
  static const error = 'error';

  /// A move to another point of the session: its `parent` is that point. `{from,
  /// summary}`: the entry that was the last one, and a summary of what was left, if any.
  static const branch = 'branch';

  /// Something an extension wrote for itself: `{extension, data}`. Neither the
  /// model nor a client gets it.
  static const record = 'record';

  /// Text of an extension for the model at this point of the conversation: `{extension, text, label}`. One with a
  /// `label` came inside a turn, and clients show it. One without follows the prompt of its turn; clients do not get it.
  static const message = 'message';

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

  /// Creates a new session file in [sessionDir].
  static EventLog create(String sessionDir) {
    final now = DateTime.now().toUtc();
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final sessionId = '$stamp-${_randomId()}';
    final file = _sessionFile(sessionDir, sessionId);
    file.parent.createSync(recursive: true);
    return EventLog._(sessionId, file, file.openSync(mode: FileMode.append));
  }

  /// Opens an existing session to append to it. [session] is a session id or
  /// a path to a log file. A line that is not a JSON entry (for example a
  /// line cut by a crash) is skipped with a warning.
  static EventLog open(String sessionDir, String session) {
    final file = File(session).existsSync() ? File(session) : _sessionFile(sessionDir, session);
    if (!file.existsSync()) throw StateError('no session "$session" in ${file.parent.path}');
    final text = file.readAsStringSync();
    final sessionId = _idOf(file);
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

  /// The id of the session of [cwd] that was used last, or null. A session
  /// with no prompt and no name does not count: a den that was only opened.
  static String? latest(String sessionDir, String cwd) {
    final used = summaries(sessionDir).where((s) => isSameDirectory(s.cwd, cwd) && s.label != null).toList()
      ..sort((a, b) => (b.used ?? '').compareTo(a.used ?? ''));
    return used.firstOrNull?.id;
  }

  /// The model of the newest session in [sessionDir], any cwd: the data of its
  /// last `model` entry, else `{provider}` of its `session_start` entry. Null
  /// when no session names a provider.
  static Map<Object?, Object?>? lastModel(String sessionDir) {
    for (final file in _files(sessionDir)) {
      final entries = file.readAsLinesSync().map(_decode).nonNulls;
      Map<Object?, Object?>? found;
      for (final e in entries) {
        final data = e['data'];
        if (data is! Map) continue;
        if (e['type'] == EntryType.model) found = data;
        if (e['type'] == EntryType.sessionStart && found == null) found = {'provider': data['provider']};
      }
      if (found?['provider'] is String) return found;
    }
    return null;
  }

  /// One summary per session, newest start first: the id, the `cwd` of the
  /// first entry, the label (the latest name, else the first prompt, else
  /// null), `ts` of the start and `used`, the time of the last prompt or name.
  /// Cut lines are skipped.
  static Iterable<({String id, Object? cwd, String? label, String? ts, String? used})> summaries(
    String sessionDir,
  ) sync* {
    for (final file in _files(sessionDir)) {
      final entries = file.readAsLinesSync().map(_decode).nonNulls.toList();
      if (entries.isEmpty) continue;
      String? data(Entry? e, String key) => e == null ? null : (e['data'] as Map?)?[key] as String?;
      final name = data(entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => {}), 'name');
      final first = entries.where((e) => e['type'] == EntryType.user).firstOrNull;
      final prompt = data(first, 'label') ?? data(first, 'text');
      final cwd = (entries.first['data'] as Map?)?['cwd'];
      final used = entries.where((e) => e['type'] == EntryType.user || e['type'] == EntryType.name).lastOrNull;
      yield (
        id: _idOf(file),
        cwd: cwd,
        label: name ?? prompt,
        ts: entries.first['ts'] as String?,
        used: used?['ts'] as String?,
      );
    }
  }

  /// Session files in [sessionDir], newest start first. File names start with
  /// the UTC start time, so name order is start order. A directory in it holds
  /// sessions that nobody continues, such as those of subagents.
  static List<File> _files(String sessionDir) {
    final dir = Directory(sessionDir);
    if (!dir.existsSync()) return [];
    return dir.listSync().whereType<File>().where((f) => f.path.endsWith('.jsonl')).toList()
      ..sort((a, b) => b.path.compareTo(a.path));
  }

  static String _idOf(File file) => file.uri.pathSegments.last.replaceFirst(RegExp(r'\.jsonl$'), '');

  List<Entry> get entries => List.unmodifiable(_entries);

  /// The session name: the data of the latest `name` entry, or null.
  String? get name {
    final entry = _entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => const {'data': {}});
    return (entry['data'] as Map)['name'] as String?;
  }

  String? get leaf => _entries.isEmpty ? null : _entries.last['id'] as String;

  /// The active branch: the entries from the root to the last one, following `parent`.
  List<Entry> get path => pathTo(_entries, leaf);

  /// Starts a new session with a copy of [path].
  static EventLog fork(String sessionDir, List<Entry> path) {
    final log = create(sessionDir);
    log._sink
      ..writeStringSync([for (final entry in path) '${jsonEncode(entry)}\n'].join())
      ..flushSync();
    log._entries.addAll(path);
    return log;
  }

  /// Appends one entry under [parent] (default: the current leaf) and flushes it to disk.
  Entry append(String type, Map<String, Object?> data, {String? parent}) {
    final entry = <String, Object?>{
      'id': _randomId(),
      'parent': parent ?? leaf,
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

/// Entries of [entries] from the root to the one with the id [leaf], following `parent`.
List<Entry> pathTo(List<Entry> entries, Object? leaf) {
  final byId = {for (final e in entries) e['id']: e};
  final path = <Entry>[];
  for (var entry = byId[leaf]; entry != null; entry = byId[entry['parent']]) {
    path.add(entry);
  }
  return path.reversed.toList();
}

File _sessionFile(String sessionDir, String sessionId) => File('$sessionDir${Platform.pathSeparator}$sessionId.jsonl');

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
