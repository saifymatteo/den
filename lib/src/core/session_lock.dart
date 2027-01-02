import 'dart:io';

import 'package:crypto/crypto.dart';

/// The lock of a den on the session that it has open, so that no other one writes the log
/// (docs/adr/0041-one-den-for-a-session.md).
///
/// All sessions of a directory share the file `locks/sessions.lock` in it, and each session is one byte of that file. The
/// bytes need not exist. The system frees a lock when the process ends, also after a crash, so nothing is left to clean
/// up. The file stays: a den that deletes it could delete the one that another den locks at that moment.
class SessionLock {
  SessionLock._(this._file, this._byte, [this.problem]);

  /// Null when the system cannot lock.
  final _LockFile? _file;
  final int _byte;

  /// Why the session has no protection, on a file system without locks. Null: it has.
  final String? problem;

  /// Takes the lock of the session [log], whose directory must exist. Null when a den has it open, this one included.
  static SessionLock? take(File log) {
    final byte = _byteOf(log);
    final _LockFile file;
    try {
      file = _LockFile.of(log.parent);
    } on FileSystemException catch (e) {
      return SessionLock._(null, byte, '$e');
    }
    // The system does not refuse a second lock of the same process.
    if (file.held.contains(byte)) return null;
    try {
      file.handle.lockSync(FileLock.exclusive, byte, byte + 1);
    } on FileSystemException catch (e) {
      file.closeUnused();
      return _heldCodes.contains(e.osError?.errorCode) ? null : SessionLock._(null, byte, '$e');
    }
    file.held.add(byte);
    return SessionLock._(file, byte);
  }

  /// The lock file of the directory [sessions]. ⚠ Only this class opens it.
  static String pathIn(Directory sessions) =>
      [sessions.resolveSymbolicLinksSync(), 'locks', 'sessions.lock'].join(Platform.pathSeparator);

  void release() {
    final file = _file;
    if (file == null || !file.held.remove(_byte)) return;
    file.handle.unlockSync(_byte, _byte + 1);
    file.closeUnused();
  }

  /// What the system answers when another process has the lock: EAGAIN on Linux and macOS, EACCES, and
  /// ERROR_LOCK_VIOLATION on Windows.
  static final _heldCodes = Platform.isWindows ? const {33} : const {11, 13, 35};

  /// The byte of the session [log]: 48 bits of the hash of its id, so two sessions do not meet.
  static int _byteOf(File log) {
    final id = log.uri.pathSegments.last.toLowerCase();
    return sha256.convert(id.codeUnits).bytes.take(6).fold(0, (sum, byte) => sum << 8 | byte);
  }
}

/// The open lock file of a directory. This process has only one handle of it: on Linux and macOS it loses all locks of a
/// file when it closes any handle of that file.
class _LockFile {
  _LockFile(this.path, this.handle);

  final String path;
  final RandomAccessFile handle;

  /// The bytes that this process locked.
  final held = <int>{};

  static final _open = <String, _LockFile>{};

  static _LockFile of(Directory sessions) {
    final path = SessionLock.pathIn(sessions);
    return _open[path] ??= _LockFile(path, (File(path)..parent.createSync()).openSync(mode: FileMode.append));
  }

  void closeUnused() {
    if (held.isNotEmpty) return;
    _open.remove(path);
    handle.closeSync();
  }
}
