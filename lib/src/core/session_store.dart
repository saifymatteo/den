import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import '../lua/host.dart' show HostError;
import 'event_log.dart';
import 'given.dart';
import 'proc.dart';
import 'session_lock.dart';

/// Why one group stays where it is.
class _Stays implements Exception {
  final String reason;
  _Stays(this.reason);
}

/// A session file, as it was when den read it.
typedef _Session = ({
  /// Its place under the directory of its group: `<id>.jsonl`, or `agents/<id>.jsonl`.
  List<String> place,
  String path,
  bool isLink,
  int modified,
  int size,
  String id,
  String? parent,
  Map<String, Object?> json,
});

/// The groups of sessions in `<data dir>/sessions`, and their trash in `<data dir>/trash`
/// (docs/adr/0044-cleanup-of-sessions.md has the reasons).
///
/// A group moves through a directory with the ending [_moving], so each call first takes back what a crash left there.
/// From the locks to the last rename nothing waits, so the exit of den cannot come in between.
class SessionStore {
  final Directory _sessions;
  final Directory _trash;

  /// Runs the program that tells on macOS which files are open.
  final Processes _procs;
  SessionStore(String dataDir, this._procs)
    : _sessions = Directory('$dataDir${Platform.pathSeparator}sessions'),
      _trash = Directory('$dataDir${Platform.pathSeparator}trash');

  static const _moving = '.moving';
  static const _deleting = '.deleting';
  static const _agents = 'agents';

  /// What the one den that cleans up locks, as if it were a session. Those end with `.jsonl`.
  static const _cleanup = 'cleanup';

  /// A group in the trash: when it came, and the id that it had.
  static final _trashName = RegExp(r'^(\d{1,15})-(.+)$');

  /// The groups, as `{id, used, open, sessions}`, the one used last first.
  Future<List<Map<String, Object?>>> groups() => _alone(() async {
    final groups = await _readGroups();
    final openFiles = await _openFiles();
    return [
      for (final MapEntry(key: id, value: sessions) in groups.entries)
        {..._jsonOf(id, sessions), 'open': _isOpen(sessions, openFiles)},
    ]..sort((a, b) => (b['used'] as int).compareTo(a['used'] as int));
  });

  /// Moves the groups [ids] to the trash, except those that are open or that someone used since [unusedSince].
  /// Returns `{done, kept}`; `kept` has the reason by id.
  Future<Map<String, Object?>> trash(List<String> ids, int unusedSince) => _alone(() async {
    final groups = await _readGroups();
    final openFiles = await _openFiles();
    return _each(ids, (id) {
      final sessions = groups[id] ?? (throw _Stays('there is no such group'));
      if (sessions.any((s) => s.isLink)) throw _Stays('one of its files is a link');
      if (_usedLast(sessions) >= unusedSince) throw _Stays('it was used');
      final locks = <SessionLock>[];
      try {
        for (final session in sessions) {
          locks.add(_lockOf(session) ?? (throw _Stays('it is open')));
        }
        if (_hasOpenFile(sessions, openFiles)) throw _Stays('it is open');
        if (sessions.any(_hasChanged)) throw _Stays('it was used');
        _moveToTrash(id, sessions);
      } finally {
        for (final lock in locks) {
          lock.release();
        }
      }
    });
  });

  /// The groups in the trash, as `{id, trashed, used, sessions}`, the newest first.
  Future<List<Map<String, Object?>>> trashed() => _alone(() async {
    final groups = await _readTrash();
    return [
      for (final MapEntry(key: name, value: sessions) in groups.entries)
        {..._jsonOf(name, sessions), 'trashed': _trashedAt(name)},
    ]..sort((a, b) => (b['trashed'] as int).compareTo(a['trashed'] as int));
  });

  /// Moves the group [name] of the trash back to where it was. It counts as used now. Throws when one of the places
  /// is taken, and then nothing moved.
  Future<void> restore(String name) => _alone(() async {
    final sessions = (await _readTrash())[name] ?? (throw StateError('the trash has no group "$name"'));
    for (final session in sessions) {
      final target = _placeIn(_sessions, session.place);
      if (_isTaken(target)) throw StateError('$target exists already; nothing moved');
    }
    final now = DateTime.now();
    for (final session in sessions) {
      File(session.path).setLastModifiedSync(now);
    }
    final dir = Directory(_inTrash(name)).renameSync(_inTrash('$name$_moving'));
    if (!_putBack(dir)) throw StateError('some of the sessions are still in the trash, because their place is taken');
  });

  /// Deletes the groups [names] of the trash for good, except those that are open, or that came or changed since
  /// [unusedSince]. Returns `{done, kept}` as [trash].
  Future<Map<String, Object?>> delete(List<String> names, int unusedSince) => _alone(() async {
    final groups = await _readTrash();
    final openFiles = await _openFiles();
    return _each(names, (name) {
      final sessions = groups[name] ?? (throw _Stays('there is no such group'));
      if (max(_usedLast(sessions), _trashedAt(name)) >= unusedSince || sessions.any(_hasChanged)) {
        throw _Stays('it came or changed meanwhile');
      }
      if (_hasOpenFile(sessions, openFiles)) throw _Stays('it is open');
      Directory(_inTrash(name)).renameSync(_inTrash('$name$_deleting')).deleteSync(recursive: true);
    });
  });

  /// Runs [work] while no other den cleans up, after [_recover].
  Future<T> _alone<T>(Future<T> Function() work) async {
    _sessions.createSync(recursive: true);
    final lock = _take(_placeIn(_sessions, const [_cleanup]));
    if (lock == null) throw StateError('another cleanup of the sessions runs; try again later');
    try {
      _recover();
      return await work();
    } finally {
      lock.release();
    }
  }

  /// The lock of a closed session, or null when a den has it open.
  static SessionLock? _lockOf(_Session session) => _take(session.path);

  /// Throws where the system cannot lock: then nobody knows what is open.
  static SessionLock? _take(String path) {
    final lock = SessionLock.take(File(path));
    if (lock?.problem case final problem?) throw StateError('cannot tell which sessions are open: $problem');
    return lock;
  }

  Map<String, Object?> _each(List<String> ids, void Function(String id) work) {
    final done = <String>[];
    final kept = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        work(id);
        done.add(id);
      } on _Stays catch (e) {
        kept[id] = e.reason;
      } on FileSystemException catch (e) {
        kept[id] = [e.message, ?e.osError?.message].join(': ');
      }
    }
    return {'done': done, 'kept': kept};
  }

  // ---------------------------------------------------------------- moves

  void _moveToTrash(String id, List<_Session> sessions) {
    final name = '${DateTime.now().millisecondsSinceEpoch}-$id';
    final dir = Directory(_inTrash('$name$_moving'))..createSync(recursive: true);
    try {
      for (final session in sessions) {
        final target = File(_placeIn(dir, session.place));
        target.parent.createSync();
        File(session.path).renameSync(target.path);
      }
      dir.renameSync(_inTrash(name));
    } on FileSystemException {
      _putBack(dir);
      rethrow;
    }
  }

  /// Ends what a crash stopped. What fails again waits for the next call.
  void _recover() {
    if (!_trash.existsSync()) return;
    for (final dir in _trash.listSync(followLinks: false).whereType<Directory>()) {
      try {
        if (dir.path.endsWith(_moving)) _putBack(dir);
        if (dir.path.endsWith(_deleting)) dir.deleteSync(recursive: true);
      } on FileSystemException {
        continue;
      }
    }
  }

  /// Moves the sessions in [dir], of the trash, back to where they were, and removes [dir]. Never overwrites: what
  /// finds its place taken becomes a new group in the trash, and this returns false.
  bool _putBack(Directory dir) {
    var complete = true;
    for (final (:place, :file) in _filesIn(dir)) {
      final target = _placeIn(_sessions, place);
      if (_isTaken(target)) {
        complete = false;
        continue;
      }
      File(target).parent.createSync(recursive: true);
      file.renameSync(target);
    }
    if (complete) {
      dir.deleteSync(recursive: true);
    } else {
      final id = _trashName.firstMatch(_nameOf(dir))?[2] ?? _nameOf(dir);
      final now = DateTime.now().millisecondsSinceEpoch;
      dir.renameSync(_inTrash('$now-${id.substring(0, id.length - _moving.length)}'));
    }
    return complete;
  }

  static bool _isTaken(String path) => FileSystemEntity.typeSync(path, followLinks: false) != .notFound;

  String _inTrash(String name) => '${_trash.path}${Platform.pathSeparator}$name';

  static String _placeIn(Directory dir, List<String> place) => [dir.path, ...place].join(Platform.pathSeparator);

  static int _trashedAt(String name) => int.parse(_trashName.firstMatch(name)![1]!);

  // ---------------------------------------------------------------- what is open

  bool _isOpen(List<_Session> sessions, Set<String> openFiles) {
    if (_hasOpenFile(sessions, openFiles)) return true;
    for (final session in sessions) {
      final lock = _lockOf(session);
      if (lock == null) return true;
      lock.release();
    }
    return false;
  }

  static bool _hasOpenFile(List<_Session> sessions, Set<String> openFiles) =>
      sessions.any((s) => openFiles.contains(s.path));

  static bool _hasChanged(_Session session) {
    final now = FileStat.statSync(session.path);
    return now.type != .file || now.modified.millisecondsSinceEpoch != session.modified || now.size != session.size;
  }

  /// The files that any process of the user has open: a den of an older version holds no lock. Throws [StateError]
  /// when the system does not tell. Empty on Windows, where an open file cannot move.
  Future<Set<String>> _openFiles() async {
    if (Platform.isWindows) return const {};
    final files = Platform.isLinux ? await Isolate.run(_openFilesOfLinux) : await _openFilesOfMac();
    // This den has the file of the locks open, so a complete answer names it.
    if (files.contains(SessionLock.pathIn(_sessions))) return files;
    throw StateError('cannot tell which sessions are open in other programs');
  }

  static Set<String> _openFilesOfLinux() {
    final files = <String>{};
    for (final process in Directory('/proc').listSync(followLinks: false)) {
      if (int.tryParse(_nameOf(process)) == null) continue;
      final List<FileSystemEntity> handles;
      try {
        handles = Directory('${process.path}/fd').listSync(followLinks: false);
      } on FileSystemException {
        // It ended, or is one of another user.
        continue;
      }
      for (final handle in handles.whereType<Link>()) {
        try {
          files.add(handle.targetSync());
        } on FileSystemException {
          // Closed since the list.
          continue;
        }
      }
    }
    return files;
  }

  Future<Set<String>> _openFilesOfMac() async {
    // It can end with an error and still tell all: it names the files that it could not look at.
    final answer = await _procs.output(
      '/usr/sbin/lsof',
      const ['-nPw', '-Fn'],
      cwd: '/',
      timeout: const Duration(seconds: 30),
    );
    return {
      for (final line in answer?.stdout.split('\n') ?? const <String>[])
        if (line.startsWith('n/')) line.substring(1),
    };
  }

  // ---------------------------------------------------------------- reading

  Future<Map<String, List<_Session>>> _readGroups() {
    final path = _sessions.path;
    return Isolate.run(() => _groupsOf(_read(Directory(path))));
  }

  Future<Map<String, List<_Session>>> _readTrash() {
    final path = _trash.path;
    return Isolate.run(() {
      final trash = Directory(path);
      if (!trash.existsSync()) return {};
      bool isGroup(Directory dir) =>
          _trashName.hasMatch(_nameOf(dir)) && !dir.path.endsWith(_moving) && !dir.path.endsWith(_deleting);
      return {
        for (final dir in trash.listSync(followLinks: false).whereType<Directory>().where(isGroup))
          if (_read(dir) case final sessions when sessions.isNotEmpty) _nameOf(dir): sessions,
      };
    });
  }

  /// The session files in [dir] and its `agents`.
  static Iterable<({List<String> place, File file})> _filesIn(Directory dir) sync* {
    for (final (:place, :file) in [
      (place: const <String>[], file: dir),
      (place: const [_agents], file: Directory(_placeIn(dir, const [_agents]))),
    ]) {
      if (!file.existsSync()) continue;
      final real = Directory(file.resolveSymbolicLinksSync());
      for (final entry in real.listSync(followLinks: false)) {
        if (entry is! Directory && entry.path.endsWith('.jsonl')) {
          yield (place: [...place, _nameOf(entry)], file: File(entry.path));
        }
      }
    }
  }

  /// The oldest first: an id starts with the time.
  static List<_Session> _read(Directory dir) =>
      [for (final (:place, :file) in _filesIn(dir)) ?_sessionOf(place, file)]..sort((a, b) => a.id.compareTo(b.id));

  /// Null for a link to nothing.
  static _Session? _sessionOf(List<String> place, File file) {
    // Before the content: a later change then shows.
    final stat = file.statSync();
    if (stat.type == .notFound) return null;
    final id = place.last.substring(0, place.last.length - '.jsonl'.length);
    final summary = EventLog.summaryOf(file);
    final parent = summary?.forkedFrom ?? summary?.subagentOf ?? summary?.openedFrom;
    final modified = stat.modified.millisecondsSinceEpoch;
    return (
      place: place,
      path: file.path,
      isLink: FileSystemEntity.isLinkSync(file.path),
      modified: modified,
      size: stat.size,
      id: id,
      parent: parent,
      json: {
        'id': id,
        'label': ?_short(summary?.label),
        'cwd': ?summary?.cwd,
        'used': modified,
        'parent': ?parent,
        if (summary?.forkedFrom != null) 'kind': 'fork' else if (summary?.subagentOf != null) 'kind': 'subagent',
      },
    );
  }

  /// The first line of [label]: a first prompt can be very long.
  static String? _short(String? label) {
    final line = label?.trim().split('\n').first;
    return line == null || line.length <= 200 ? line : '${line.substring(0, 200)}…';
  }

  /// [sessions] by group, whose id is that of its first session. A session and its parent are in one group.
  static Map<String, List<_Session>> _groupsOf(List<_Session> sessions) {
    final first = {for (final session in sessions) session.id: session.id};
    String firstOf(String id) => first[id] == id ? id : first[id] = firstOf(first[id]!);
    for (final session in sessions) {
      if (!first.containsKey(session.parent)) continue;
      final (a, b) = (firstOf(session.id), firstOf(session.parent!));
      // The older one names the group.
      a.compareTo(b) < 0 ? first[b] = a : first[a] = b;
    }
    final groups = <String, List<_Session>>{};
    for (final session in sessions) {
      groups.putIfAbsent(firstOf(session.id), () => []).add(session);
    }
    return groups;
  }

  static Map<String, Object?> _jsonOf(String id, List<_Session> sessions) => {
    'id': id,
    'used': _usedLast(sessions),
    'sessions': [for (final session in sessions) session.json],
  };

  static int _usedLast(List<_Session> sessions) => sessions.map((s) => s.modified).reduce(max);

  static String _nameOf(FileSystemEntity entry) => entry.path.substring(entry.parent.path.length + 1);
}

/// Serves `den.sessions.<name>` with [args], for the sessions in [dataDir].
Future<Object?> serveSessions(String name, String dataDir, Processes procs, Map<String, Object?> args) async {
  final store = SessionStore(dataDir, procs);
  List<String> ids() => [
    for (final id in listOf('ids', args['ids']))
      if (id is String) id else throw HostError('an id must be a text'),
  ];
  int unusedSince() => switch (args['unused_since']) {
    final num time when time.isFinite => time.toInt(),
    _ => throw HostError('unused_since must be a time in milliseconds'),
  };
  try {
    return switch (name) {
      'groups' => await store.groups(),
      'trash' => await store.trash(ids(), unusedSince()),
      'trashed' => await store.trashed(),
      'restore' => await store.restore('${args['id']}').then((_) => null),
      'delete' => await store.delete(ids(), unusedSince()),
      _ => throw ArgumentError(name),
    };
  } on HostError catch (e) {
    throw HostError('den.sessions.$name: ${e.message}');
  } on StateError catch (e) {
    throw HostError('den.sessions.$name: ${e.message}');
  } on FileSystemException catch (e) {
    throw HostError('den.sessions.$name: ${[e.message, ?e.osError?.message].join(': ')}: ${e.path}');
  }
}
