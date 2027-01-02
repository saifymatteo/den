import 'dart:io';

/// [path] as an absolute path; a relative one starts at [cwd].
String resolvePath(String path, String cwd) => File(path).isAbsolute ? path : '$cwd${Platform.pathSeparator}$path';

/// The directory [path] as an absolute path without `.` and `..` parts, so its parents are the real ones.
/// `..` after a symlink goes where the system goes: then this is the real path.
String absolutePath(String path) {
  final full = Directory(path).absolute.path;
  if (!RegExp(r'[/\\]\.\.?([/\\]|$)').hasMatch(full)) return full;
  final clean = Directory(full).uri.normalizePath().toFilePath();
  final real = Directory(full);
  if (real.existsSync() && !FileSystemEntity.identicalSync(full, clean)) return real.resolveSymbolicLinksSync();
  return File(clean).parent.path == clean ? clean : clean.replaceFirst(RegExp(r'[/\\]$'), '');
}

/// As [absolutePath], for a file that can be missing, also with its directory.
String absoluteFilePath(String path) {
  var existing = File(path).absolute.parent;
  final missing = [File(path).uri.pathSegments.last];
  while (!existing.existsSync() && existing.path != existing.parent.path) {
    missing.insert(0, existing.path.substring(existing.parent.path.length).replaceFirst(RegExp(r'^[/\\]'), ''));
    existing = existing.parent;
  }
  final parent = absolutePath(existing.path).replaceFirst(RegExp(r'[/\\]$'), '');
  return absolutePath([parent, ...missing].join(Platform.pathSeparator));
}

/// The absolute [path] in the form that compares: no trailing separator, and
/// on Windows, which ignores case, `/` for `\` and lower case.
String comparablePath(String path, {required bool windows}) {
  final plain = windows ? path.replaceAll(r'\', '/').toLowerCase() : path;
  return plain.replaceFirst(RegExp(r'(?<=.)/+$'), '');
}

/// Whether [logged], the `cwd` of a session, is the directory [cwd]. A relative
/// one in an old log can be any directory, so it never is.
bool isSameDirectory(Object? logged, String cwd) {
  if (logged is! String || !File(logged).isAbsolute) return false;
  String key(String path) => comparablePath(absolutePath(path), windows: Platform.isWindows);
  return key(logged) == key(cwd);
}

/// Resolves [path] (relative to [root] or absolute) to a real path inside
/// [root], following symlinks. Returns null when the path leaves [root].
///
/// The OS resolves the longest existing prefix, so `..` after a symlink goes
/// where the OS would go. The rest (a file to create) may not contain `..`,
/// and a dangling symlink is refused because a write would follow it.
String? confine(String path, String root) {
  final sep = Platform.pathSeparator;
  final realRoot = Directory(root).resolveSymbolicLinksSync();
  var head = resolvePath(path, root);
  final tail = <String>[];
  while (FileSystemEntity.typeSync(head, followLinks: false) == FileSystemEntityType.notFound) {
    final parent = File(head).parent.path;
    if (parent == head) return null;
    tail.insert(0, head.substring(parent.length).replaceFirst(_leadingSeparators, ''));
    head = parent;
  }
  if (tail.contains('..')) return null;
  final String real;
  try {
    real = File(head).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null; // a dangling symlink, or a part that cannot be read
  }
  final inside = real == realRoot || real.startsWith(realRoot.endsWith(sep) ? realRoot : '$realRoot$sep');
  return inside ? [real, ...tail].join(sep) : null;
}

/// Leading path separators: `/` and `\` on Windows, `/` elsewhere.
RegExp leadingSeparators({required bool windows}) => RegExp(windows ? r'^[/\\]+' : '^/+');

final _leadingSeparators = leadingSeparators(windows: Platform.isWindows);

/// The home directory of the user in [env], or null.
String? homeOf(Map<String, String> env) => env['HOME'] ?? env['USERPROFILE'];

/// [path] with [home] in the place of a `~` at its start.
String expandHome(String path, String? home) =>
    home != null && RegExp(r'^~([/\\]|$)').hasMatch(path) ? '$home${path.substring(1)}' : path;
