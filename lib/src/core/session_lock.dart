import 'dart:convert';
import 'dart:io';

/// A lock that tells all dens which sessions are open, and who cleans up (docs/adr/0042-cleanup-of-sessions.md).
///
/// All locks of a session directory are bytes of one file, `open.lock`. Nobody deletes it: else one den could lock the
/// deleted file, and another one a new file of the same name. The log itself has no lock: on Windows that stops others
/// from reading. The system frees the locks when the process ends, also after a crash.
class SessionLock {
  final _LockFile _file;
  final int _byte;
  var _held = true;
  SessionLock._(this._file, this._byte);

  /// The byte that no session has.
  static const _cleanupByte = 0;

  /// How often [open] tries. A cleanup that only looks holds a lock for an instant.
  static const _tries = 10;

  /// Marks the session of [log] as open, in this den and for all others. Several dens can do so, but none while one
  /// holds it [exclusive]. Returns null then. On a file system without locks, this gives one that holds nothing.
  static SessionLock? open(File log, {bool exclusive = false}) {
    for (var left = _tries; ; left--) {
      try {
        final lock = _take(log.parent, _byteOf(log), exclusive: exclusive);
        if (lock != null || left <= 1) return lock;
      } on FileSystemException {
        return SessionLock._(_LockFile.none, 0);
      }
      sleep(const Duration(milliseconds: 20));
    }
  }

  /// Takes the session of [log] for a move, or returns null when a den has it open. Throws [FileSystemException] when
  /// nobody can tell.
  static SessionLock? closed(File log) => _take(log.parent, _byteOf(log), exclusive: true);

  /// The lock of the one den that cleans up [sessions], or null when another one does.
  static SessionLock? cleanup(Directory sessions) => _take(sessions, _cleanupByte, exclusive: true);

  /// The file with the locks of the sessions in [dir].
  static String fileIn(Directory dir) => '${dir.resolveSymbolicLinksSync()}${Platform.pathSeparator}open.lock';

  void release() {
    if (!_held) return;
    _held = false;
    _file.unlock(_byte);
  }

  static SessionLock? _take(Directory dir, int byte, {required bool exclusive}) {
    final file = _LockFile.of(dir);
    return file.lock(byte, exclusive: exclusive) ? SessionLock._(file, byte) : null;
  }

  /// The same in every den and on every system. Two sessions with the same byte only stay longer than they must.
  static int _byteOf(File log) {
    // FNV-1a, 32 bits.
    var hash = 0x811c9dc5;
    for (final byte in utf8.encode(log.uri.pathSegments.last.toLowerCase())) {
      hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
    }
    return _cleanupByte + 1 + hash;
  }
}

/// The `open.lock` of one directory, and what this process locks there. On Linux and macOS, a process never conflicts
/// with itself and loses all its locks of a file when it closes any handle of it. So there is one handle for each
/// file, and den counts its own locks.
class _LockFile {
  final String? _path;
  RandomAccessFile? _handle;

  /// The number of shared locks by byte; -1 for an exclusive one.
  final _own = <int, int>{};
  _LockFile._(this._path);

  static final none = _LockFile._(null);
  static final _all = <String, _LockFile>{};

  static _LockFile of(Directory dir) {
    final path = SessionLock.fileIn(dir);
    return _all[path] ??= _LockFile._(path);
  }

  /// Returns false when someone else has a lock that does not go with this one.
  bool lock(int byte, {required bool exclusive}) {
    final own = _own[byte] ?? 0;
    if (own < 0 || own > 0 && exclusive) return false;
    if (own == 0) {
      final handle = _handle ??= File(_path!).openSync(mode: FileMode.append);
      try {
        handle.lockSync(exclusive ? FileLock.exclusive : FileLock.shared, byte, byte + 1);
      } on FileSystemException catch (e) {
        _closeUnused();
        if (_isTaken(e)) return false;
        rethrow;
      }
    }
    _own[byte] = exclusive ? -1 : own + 1;
    return true;
  }

  void unlock(int byte) {
    final own = _own[byte];
    if (own == null) return;
    if (own > 1) {
      _own[byte] = own - 1;
      return;
    }
    _own.remove(byte);
    if (_own.isNotEmpty) _handle?.unlockSync(byte, byte + 1);
    _closeUnused();
  }

  /// Closing the file frees what is left.
  void _closeUnused() {
    if (_own.isNotEmpty) return;
    _handle?.closeSync();
    _handle = null;
  }

  /// EACCES or EAGAIN (Linux 11, macOS 35), or ERROR_LOCK_VIOLATION.
  static bool _isTaken(FileSystemException e) => switch (e.osError?.errorCode) {
    33 when Platform.isWindows => true,
    13 || 11 || 35 when !Platform.isWindows => true,
    _ => false,
  };
}
