import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'confine.dart';
import 'session_lock.dart';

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

/// What a list of sessions shows of one; see [EventLog.summaries].
typedef SessionSummary = ({
  String id,
  Object? cwd,
  String? label,
  String? ts,
  String? used,
  String? forkedFrom,
  String? subagentOf,
});

/// Append-only JSONL log of one session. Each entry has `id`, `parent`,
/// `type`, `ts` (UTC ISO 8601) and `data`. The leaf is the last entry.
class EventLog {
  final String sessionId;
  final File file;
  final List<Entry> _entries = [];
  final RandomAccessFile _sink;

  /// Held until [close], so no other den can open this session.
  final SessionLock _lock;

  /// Problems with the log or its lock, for clients to show.
  final List<String> warnings = [];

  EventLog._(this.sessionId, this.file, this._sink, this._lock) {
    if (_lock.problem case final problem?) {
      warnings.add('another den can open this session too, and mix up its history: cannot lock it ($problem)');
    }
  }

  /// Creates a new session file in [sessionDir].
  static EventLog create(String sessionDir) {
    final now = DateTime.now().toUtc();
    final stamp = now.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final sessionId = '$stamp-${_randomId()}';
    final file = _sessionFile(sessionDir, sessionId);
    file.parent.createSync(recursive: true);
    // First the lock: another den lists the session as soon as its file is there.
    final lock = SessionLock.take(file)!; // Nobody knows the new id.
    try {
      return EventLog._(sessionId, file, file.openSync(mode: FileMode.append), lock);
    } catch (_) {
      lock.release();
      rethrow;
    }
  }

  /// Opens an existing session to append to it. [session] is the id of one in
  /// [sessionDirs] or a path to a log file. A line that is not a JSON entry
  /// (for example a line cut by a crash) is skipped with a warning. Throws
  /// [StateError] for a session that is open already.
  static EventLog open(List<String> sessionDirs, String session) {
    final places = [File(session), for (final dir in sessionDirs) _sessionFile(dir, session)];
    final file = places.where((f) => f.existsSync()).firstOrNull;
    if (file == null) throw StateError('no session "$session" in ${sessionDirs.first}');
    final lock = SessionLock.take(file);
    if (lock == null) throw StateError(_whyOpen(file));
    try {
      return _read(file, lock);
    } catch (_) {
      lock.release();
      rethrow;
    }
  }

  /// Why nobody can open the session [file] now, and what to do.
  static String _whyOpen(File file) {
    final entries = file.readAsLinesSync().map(_decode).nonNulls;
    // A subagent that gets a follow-up starts again, without a parent. So does one that the user opened. A fork of it
    // has its starts too, and then one of its own.
    final origins = [
      for (final e in entries)
        if (e case {'type': EntryType.sessionStart, 'data': final Map<String, Object?> data})
          if (data['subagent_of'] != null || data['forked_from'] != null) data,
    ];
    return origins.lastOrNull?['subagent_of'] != null
        ? 'the subagent of session "${_idOf(file)}" still runs, or is open in another den; wait for its end, or stop it'
        : 'session "${_idOf(file)}" is already open; close it there first, with /new or the exit of that den';
  }

  static EventLog _read(File file, SessionLock lock) {
    final text = file.readAsStringSync();
    final log = EventLog._(_idOf(file), file, file.openSync(mode: FileMode.append), lock);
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
  /// null), `ts` of the start, `used`, the time of the last prompt or name, and
  /// the original of a fork or the session that started a subagent.
  /// Cut lines are skipped.
  static Iterable<SessionSummary> summaries(String sessionDir) sync* {
    for (final file in _files(sessionDir)) {
      final entries = file.readAsLinesSync().map(_decode).nonNulls.toList();
      if (entries.isEmpty) continue;
      String? data(Entry? e, String key) => e == null ? null : (e['data'] as Map?)?[key] as String?;
      final name = data(entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => {}), 'name');
      final first = entries.where((e) => e['type'] == EntryType.user).firstOrNull;
      final prompt = data(first, 'label') ?? data(first, 'text');
      final cwd = (entries.first['data'] as Map?)?['cwd'];
      // A fork has the starts of its original too, so its own one is the last with a parent.
      final started = entries.lastWhere(
        (e) => e['type'] == EntryType.sessionStart && (data(e, 'forked_from') ?? data(e, 'subagent_of')) != null,
        orElse: () => {},
      );
      final used = entries.where((e) => e['type'] == EntryType.user || e['type'] == EntryType.name).lastOrNull;
      yield (
        id: _idOf(file),
        cwd: cwd,
        label: name ?? prompt,
        ts: entries.first['ts'] as String?,
        used: used?['ts'] as String?,
        forkedFrom: data(started, 'forked_from'),
        subagentOf: data(started, 'subagent_of'),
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
    try {
      log._sink
        ..writeStringSync([for (final entry in path) '${jsonEncode(entry)}\n'].join())
        ..flushSync();
    } catch (_) {
      log.close();
      rethrow;
    }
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

  void close() {
    _sink.closeSync();
    _lock.release();
  }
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
