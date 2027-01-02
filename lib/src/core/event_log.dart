import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'confine.dart';
import 'images.dart' show imageIds, mediaTypeOf;
import 'log_lines.dart';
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

  /// A call that a tool made, and its result: the data of `tool_call` and `tool_result`, and `parent`, the id of the
  /// call of that tool. Clients get them; the model does not (ADR 0040).
  static const innerCall = 'inner_call';
  static const innerResult = 'inner_result';
  static const compact = 'compact';

  /// `{message, ends_turn}`. ends_turn: true when a turn failed or was cancelled; else it is not there.
  static const error = 'error';

  /// A move to another point of the session: its `parent` is that point. `{from,
  /// summary}`: the entry that was the last one, and a summary of what was left, if any.
  static const branch = 'branch';

  /// Something an extension wrote for itself: `{extension, data}`. Neither the
  /// model nor a client gets it. A `user`, `tool_result` or `inner_result` entry can have one in its field `record`.
  static const record = 'record';

  /// Text of an extension for the model at this point of the conversation: `{extension, text, label}`. One with a
  /// `label` came inside a turn, or with the first prompt of an opened session, and clients show it. One without follows
  /// the prompt of its turn; clients do not get it.
  static const message = 'message';

  /// An image that a tool result names: `{id, media_type, bytes, data}`, with the data as base64. It is in no branch:
  /// see [EventLog.addImage].
  static const image = 'image';

  /// An image file that an extension showed to the user: `{from, path, text, width, height}`. Clients get it; the model
  /// does not (ADR 0043).
  static const shownImage = 'shown_image';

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
  String? openedFrom,
});

/// Where a session comes from.
extension SessionOrigin on SessionSummary {
  /// The session under which this one stands in a list.
  String? get parent => forkedFrom ?? subagentOf ?? openedFrom;

  /// `fork`, `subagent`, or null for one that the user or an extension started.
  String? get kind => forkedFrom != null
      ? 'fork'
      : subagentOf != null
      ? 'subagent'
      : null;
}

/// Append-only JSONL log of one session. Each entry has `id`, `parent`,
/// `type`, `ts` (UTC ISO 8601) and `data`. The leaf is the last entry.
class EventLog {
  final String sessionId;
  final File file;
  final List<Entry> _entries = [];

  /// Where the line of each image is, by its id. The data stays on disk.
  final _images = <String, LinePlace>{};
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
    final missing = StateError('no session "$session" in ${sessionDirs.first}');
    final file = places.where((f) => f.existsSync()).firstOrNull ?? (throw missing);
    final lock = _take(file);
    // A cleanup can have moved the file before this den had the lock. To open it then would make an empty one.
    if (!file.existsSync()) {
      lock?.release();
      throw missing;
    }
    if (lock == null) throw StateError(_whyOpen(file));
    try {
      return _read(file, lock);
    } catch (_) {
      lock.release();
      rethrow;
    }
  }

  /// The lock of [file], or null when it is open. Tries twice: a cleanup that only looks has each lock for an instant.
  static SessionLock? _take(File file) {
    final lock = SessionLock.take(file);
    if (lock != null) return lock;
    sleep(const Duration(milliseconds: 50));
    return SessionLock.take(file);
  }

  /// Why nobody can open the session [file] now, and what to do.
  static String _whyOpen(File file) {
    // A subagent that gets a follow-up starts again, without a parent. So does one that the user opened. A fork of it
    // has its starts too, and then one of its own.
    final origins = [
      for (final e in _entriesIn(file))
        if (e case {'type': EntryType.sessionStart, 'data': final Map<String, Object?> data})
          if (data['subagent_of'] != null || data['forked_from'] != null) data,
    ];
    return origins.lastOrNull?['subagent_of'] != null
        ? 'the subagent of session "${_idOf(file)}" still runs, or is open in another den; wait for its end, or stop it'
        : 'session "${_idOf(file)}" is already open; close it there first, with /new or the exit of that den';
  }

  static EventLog _read(File file, SessionLock lock) {
    final log = EventLog._(_idOf(file), file, file.openSync(mode: FileMode.append), lock);
    final size = log._sink.lengthSync();
    var end = 0;
    for (final (:number, :place, :entry) in readLogLines(log._sink)) {
      end = place.start + place.length;
      if (entry == null) {
        log.warnings.add('${file.path}: line $number is not a valid entry; skipped');
      } else if (entry case {'type': EntryType.image, 'data': {'id': final String id}}) {
        log._images.putIfAbsent(id, () => place);
      } else {
        log._entries.add(entry);
      }
    }
    log._sink.setPositionSync(size);
    // End a cut line, so the next entry starts on a line of its own.
    if (end == size && size > 0) log._sink.writeStringSync('\n');
    return log;
  }

  /// Whether one of [sessionDirs] has the session with this [id].
  static bool exists(List<String> sessionDirs, String id) =>
      sessionDirs.any((dir) => _sessionFile(dir, id).existsSync());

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
      final entries = _entriesIn(file);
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
  /// the original of a fork, the session that started a subagent, or the one that an extension gave as the parent.
  /// Cut lines are skipped.
  static Iterable<SessionSummary> summaries(String sessionDir) sync* {
    for (final file in _files(sessionDir)) {
      if (summaryOf(file) case final summary?) yield summary;
    }
  }

  /// What [summaries] gives of the session in [file]. Null when it has no valid entry.
  static SessionSummary? summaryOf(File file) {
    final entries = _entriesIn(file);
    if (entries.isEmpty) return null;
    String? data(Entry? e, String key) => e == null ? null : (e['data'] as Map?)?[key] as String?;
    final name = data(entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => {}), 'name');
    final first = entries.where((e) => e['type'] == EntryType.user).firstOrNull;
    final prompt = data(first, 'label') ?? data(first, 'text');
    final cwd = (entries.first['data'] as Map?)?['cwd'];
    // A fork has the starts of its original too, so its own one is the last with a parent.
    final started = entries.lastWhere(
      (e) =>
          e['type'] == EntryType.sessionStart &&
          (data(e, 'forked_from') ?? data(e, 'subagent_of') ?? data(e, 'opened_from')) != null,
      orElse: () => {},
    );
    final used = entries.where((e) => e['type'] == EntryType.user || e['type'] == EntryType.name).lastOrNull;
    return (
      id: _idOf(file),
      cwd: cwd,
      label: name ?? prompt,
      ts: entries.first['ts'] as String?,
      used: used?['ts'] as String?,
      forkedFrom: data(started, 'forked_from'),
      subagentOf: data(started, 'subagent_of'),
      openedFrom: data(started, 'opened_from'),
    );
  }

  /// The valid entries of [file].
  static List<Entry> _entriesIn(File file) {
    final open = file.openSync();
    try {
      return [for (final line in readLogLines(open)) ?line.entry];
    } finally {
      open.closeSync();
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

  /// All entries but the images.
  List<Entry> get entries => List.unmodifiable(_entries);

  /// The session name: the data of the latest `name` entry, or null.
  String? get name {
    final entry = _entries.lastWhere((e) => e['type'] == EntryType.name, orElse: () => const {'data': {}});
    return (entry['data'] as Map)['name'] as String?;
  }

  String? get leaf => _entries.isEmpty ? null : _entries.last['id'] as String;

  /// The active branch: the entries from the root to the last one, following `parent`.
  List<Entry> get path => pathTo(_entries, leaf);

  /// Starts a new session with a copy of [path] and of the images that it names.
  EventLog fork(String sessionDir) {
    final log = create(sessionDir);
    final path = this.path;
    try {
      log._sink
        ..writeStringSync([for (final entry in path) '${jsonEncode(entry)}\n'].join())
        ..flushSync();
      log._entries.addAll(path);
      for (final image in imagesNamedIn(path)) {
        if (imageData(image) case final data?) log.addImage(image, data);
      }
    } catch (_) {
      log.close();
      rethrow;
    }
    return log;
  }

  /// Appends one entry under [parent] (default: the current leaf) and flushes it to disk.
  Entry append(String type, Map<String, Object?> data, {String? parent}) {
    final entry = _write(type, data, parent: parent);
    _entries.add(entry);
    return entry;
  }

  /// The ids of the images in this log.
  Set<String> get images => _images.keys.toSet();

  /// Writes the image [id] with its base64 [data], if the log does not have it. No entry gets an image as its parent,
  /// so every branch can use it, and no compaction takes it away.
  void addImage(String id, String data) {
    if (_images.containsKey(id)) return;
    final start = _sink.positionSync();
    // The reader of the log needs `bytes` right before `data`: it tells how long the data is.
    _write(EntryType.image, {
      'id': id,
      'media_type': mediaTypeOf(id),
      'bytes': data.length ~/ 4 * 3 - '='.allMatches(data).length,
      'data': data,
    });
    _images[id] = (start: start, length: _sink.positionSync() - start - 1);
  }

  /// The base64 data of the image [id], or null when this log does not have it.
  String? imageData(String id) {
    final place = _images[id];
    final entry = place == null ? null : readLineAt(_sink, place);
    return switch (entry?['data']) {
      {'data': final String data} => data,
      _ => null,
    };
  }

  Entry _write(String type, Map<String, Object?> data, {String? parent}) {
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

/// The record `{extension, data}` that [entry] is, or that stands in the same line, or null.
Map<Object?, Object?>? recordOf(Entry entry) {
  final data = entry['data'] as Map;
  return entry['type'] == EntryType.record ? data : data['record'] as Map?;
}

/// [entry] as clients get it.
Entry withoutRecord(Entry entry) => switch (entry['data']) {
  final Map<Object?, Object?> data when data.containsKey('record') => {
    ...entry,
    'data': {...data}..remove('record'),
  },
  _ => entry,
};

/// The ids of the images that the tool results in [entries] name, each once.
Set<String> imagesNamedIn(Iterable<Entry> entries) => {
  for (final entry in entries)
    if (entry['type'] == EntryType.toolResult) ...imageIds((entry['data'] as Map)['images']),
};

File _sessionFile(String sessionDir, String sessionId) => File('$sessionDir${Platform.pathSeparator}$sessionId.jsonl');

final _random = Random.secure();

String _randomId() => List.generate(6, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
