import 'dart:io';

/// The lock of a subagent on its session, so that no other den writes the log (docs/adr/0033-the-tree-of-resume.md).
///
/// It is on a file of its own beside the log. On Windows a lock stops others from reading, and on Linux and macOS a
/// process loses its lock when it closes any handle of the locked file, such as one that read the log. The system frees
/// it when the process ends, also after a crash.
class SessionLock {
  SessionLock._(this._file, this._handle);

  final File _file;
  final RandomAccessFile _handle;

  static File _fileOf(File log) => File('${log.path.replaceFirst(RegExp(r'\.jsonl$'), '')}.lock');

  /// Takes the lock of the new session [log].
  static SessionLock hold(File log) {
    final file = _fileOf(log);
    return SessionLock._(file, file.openSync(mode: FileMode.append)..lockSync());
  }

  /// Whether another process holds the lock of [log]. Nobody takes the lock of an existing session, so a free one
  /// stays free: the file that a crash left goes.
  static bool isHeld(File log) {
    final file = _fileOf(log);
    if (!file.existsSync()) return false;
    final handle = file.openSync(mode: FileMode.append);
    try {
      handle.lockSync();
    } on FileSystemException {
      return true;
    } finally {
      handle.closeSync();
    }
    _delete(file);
    return false;
  }

  void release() {
    _handle.closeSync();
    _delete(_file);
  }

  /// A lock file that stays does no harm.
  static void _delete(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      return;
    }
  }
}
