import 'dart:io';

/// [path] as an absolute path; a relative one starts at [cwd].
String resolvePath(String path, String cwd) => File(path).isAbsolute ? path : '$cwd${Platform.pathSeparator}$path';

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
