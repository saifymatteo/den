import 'dart:io';

/// The git branch of the repository around [cwd], or the short commit id of a
/// detached HEAD. Null outside git. Reads `.git` files, so it needs no git binary.
String? gitBranch(String cwd) {
  for (Directory? dir = Directory(cwd).absolute; dir != null; dir = dir.parent.path == dir.path ? null : dir.parent) {
    final dotGit = '${dir.path}${Platform.pathSeparator}.git';
    var gitDir = dotGit;
    if (File(dotGit).existsSync()) {
      // A worktree or submodule: `.git` is a file with `gitdir: <path>`.
      final line = File(dotGit).readAsStringSync().trim();
      if (!line.startsWith('gitdir:')) return null;
      final path = line.substring('gitdir:'.length).trim();
      gitDir = File(path).isAbsolute ? path : '${dir.path}${Platform.pathSeparator}$path';
    } else if (!Directory(dotGit).existsSync()) {
      continue;
    }
    final head = File('$gitDir${Platform.pathSeparator}HEAD');
    if (!head.existsSync()) return null;
    final ref = head.readAsStringSync().trim();
    const prefix = 'ref: refs/heads/';
    if (ref.startsWith(prefix)) return ref.substring(prefix.length);
    return ref.length >= 7 ? ref.substring(0, 7) : null;
  }
  return null;
}
