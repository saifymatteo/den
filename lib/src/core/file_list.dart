import 'dart:collection';
import 'dart:io';

import '../lua/host.dart' show HostError;
import 'proc.dart';

/// The most files in one list, so a huge directory cannot hold up den.
const maxListedFiles = 50000;

/// The files under [cwd] and their directories, sorted, relative to it, with `/` between the parts on every platform.
/// A directory ends with `/`. In a git repository the files that git ignores are left out; elsewhere, or without a git
/// binary, hidden names and `node_modules` are.
Future<List<String>> listFiles(Processes procs, String cwd) async {
  var files = await _gitFiles(procs, cwd);
  // Empty also when git ignores [cwd] itself.
  if (files == null || files.isEmpty) files = await _walk(cwd);
  final paths = SplayTreeSet<String>();
  for (final file in files.take(maxListedFiles)) {
    paths.add(file);
    for (var end = file.indexOf('/'); end >= 0; end = file.indexOf('/', end + 1)) {
      paths.add(file.substring(0, end + 1));
    }
  }
  return paths.toList();
}

/// What is right in [directory], sorted, also hidden names; a directory ends with `/`. Empty when den cannot read it.
Future<List<String>> listDirectoryNames(String directory) async {
  final names = <String>[];
  try {
    // A link counts as what it points to.
    await for (final entry in Directory(directory).list().take(maxListedFiles)) {
      final name = _nameOf(entry);
      if (name != '.git') names.add(entry is Directory ? '$name/' : name);
    }
  } on FileSystemException {
    // The user may still be typing its name.
  }
  return names..sort();
}

String _nameOf(FileSystemEntity entry) => entry.path.split(Platform.isWindows ? RegExp(r'[\\/]') : '/').last;

/// The tracked and the new files, or null outside a repository.
Future<Iterable<String>?> _gitFiles(Processes procs, String cwd) async {
  final [listed, deleted] = await Future.wait([
    _lsFiles(procs, cwd, ['--cached', '--others', '--exclude-standard']),
    _lsFiles(procs, cwd, ['--deleted']),
  ]);
  if (listed == null) return null;
  final gone = {...?deleted};
  return listed.where((file) => !gone.contains(file));
}

Future<List<String>?> _lsFiles(Processes procs, String cwd, List<String> which) async {
  final owner = Object();
  final out = StringBuffer();
  try {
    final started = await procs.spawn(owner, {
      'cmd': 'git',
      // The configuration of a repository can name a program as its file monitor: a list must not run it.
      'args': ['-c', 'core.fsmonitor=false', 'ls-files', '-z', ...which],
      'timeout': 10000,
      // A cancel of the turn must not stop it.
      'background': true,
    }, cwd);
    while (true) {
      final event = await procs.read(owner, {'id': started['id']});
      if (event['stream'] == 'stdout') out.write(event['data']);
      if (event.containsKey('exit')) {
        if (event['exit'] != 0) return null;
        return out.toString().split('\x00').where((file) => file.isNotEmpty).toList();
      }
    }
  } on HostError {
    // No git on PATH.
    return null;
  }
}

/// The files under [cwd], those of the upper directories first. It follows no links.
Future<List<String>> _walk(String cwd) async {
  final files = <String>[];
  final waiting = Queue.of(['']);
  var seen = 0;
  while (waiting.isNotEmpty && seen < maxListedFiles) {
    final parent = waiting.removeFirst();
    try {
      await for (final entry in Directory('$cwd/$parent').list(followLinks: false)) {
        if (++seen > maxListedFiles) break;
        final name = _nameOf(entry);
        if (name.startsWith('.') || name == 'node_modules') continue;
        entry is Directory ? waiting.add('$parent$name/') : files.add('$parent$name');
      }
    } on FileSystemException {
      // A directory that den may not read, or that just went away.
    }
  }
  return files;
}
