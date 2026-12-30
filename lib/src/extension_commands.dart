import 'dart:convert';
import 'dart:io';

import 'core/extensions.dart';
import 'core/settings.dart';

/// Asks a yes-or-no question; null when nobody can answer.
typedef Confirm = bool? Function(String question);

/// Asks on the terminal. Without one, as in a script, nobody can answer.
bool? confirmOnTerminal(String question) {
  if (!stdin.hasTerminal) return null;
  stdout.write('$question [y/N] ');
  // No line at all: Dart takes /dev/null for a terminal.
  final answer = stdin.readLineSync();
  return answer == null ? null : const {'y', 'yes'}.contains(answer.trim().toLowerCase());
}

final _name = RegExp(r'^[a-z0-9][a-z0-9_-]*$');

/// `den list`, `install`, `remove` and the extension part of `update`. Each
/// returns the exit code. A running den sees the result after `/reload`.
class ExtensionCommands {
  ExtensionCommands(this.dataDir, {required this.out, required this.err, required this.confirm});

  final String dataDir;
  final StringSink out;
  final StringSink err;
  final Confirm confirm;

  int list() => _reported(() {
    for (final e in findExtensions(dataDir, Settings.read(dataDir)).where((e) => !e.hidden)) {
      final state = !e.enabled ? 'off' : (e.problem == null ? 'on' : 'not loaded: ${e.problem}');
      out.writeln('${e.name.padRight(16)} ${state.padRight(4)} ${e.origin}');
    }
    return 0;
  });

  Future<int> install(String argument) => _reportedAsync(() async {
    final settings = Settings.read(dataDir);
    final source = isGitSource(argument) ? argument : _directory(argument);
    final files = await _open(source);
    try {
      final manifest = _manifest(files.dir);
      final old = settings.installed[manifest.name];
      final bundled = ExtensionSource.bundled().any((e) => e.manifest.name == manifest.name);
      final replaces = old != null && old.source != source
          ? old.source
          : (old == null && bundled ? 'the bundled "${manifest.name}"' : null);
      out.writeln('${manifest.name} from $source${files.commit == null ? '' : ' (${_short(files.commit!)})'}');
      if (replaces != null) out.writeln('⚠ It replaces $replaces.');
      out.writeln('It can read and change the whole session: prompts, tool calls and their results.');
      _explain(manifest.capabilities);
      if (!_agreed('Install it?')) return 1;
      _keep(files, manifest.name, (settings) {
        // Who installs an extension wants it on, also when the bundled one of that name was off.
        if (old == null) settings.disabled.remove(manifest.name);
        settings.installed[manifest.name] = (source: source, capabilities: manifest.capabilities);
      });
      out.writeln('installed ${manifest.name}; use /reload in a running den');
      return 0;
    } finally {
      files.discard();
    }
  });

  int remove(String name) => _reported(() {
    if (!Settings.read(dataDir).installed.containsKey(name)) {
      throw StateError('"$name" is not installed; to turn off a bundled extension, use /extensions in den');
    }
    Settings.change(dataDir, (settings) {
      settings.installed.remove(name);
      settings.disabled.remove(name);
    });
    if (_name.hasMatch(name)) _delete(Directory(installedDir(dataDir, name)));
    out.writeln('removed $name');
    return 0;
  });

  /// Updates the installed extension [name], or all of them. One that fails does not stop the others.
  Future<int> update([String? name]) => _reportedAsync(() async {
    final settings = Settings.read(dataDir);
    if (name != null && !settings.installed.containsKey(name)) throw StateError('"$name" is not installed');
    final names = name != null ? [name] : (settings.installed.keys.toList()..sort());
    if (names.isEmpty) out.writeln('no extensions are installed');
    var code = 0;
    for (final name in names) {
      final result = await _reportedAsync(() => _updateOne(settings, name), prefix: '$name: ');
      if (result != 0) code = result;
    }
    return code;
  });

  Future<int> _updateOne(Settings settings, String name) async {
    final (:source, :capabilities) = settings.installed[name]!;
    final files = await _open(source);
    try {
      final manifest = _manifest(files.dir);
      if (manifest.name != name) throw StateError('it has a new name, "${manifest.name}"; install it again');
      final more = manifest.capabilities.difference(capabilities);
      if (more.isNotEmpty) {
        out.writeln('$name wants more access.');
        _explain(more);
        if (!_agreed('Update it?')) return 1;
      }
      final old = files.commit == null ? null : await _commit(installedDir(dataDir, name));
      // Also for the same commit: the installed files can be damaged.
      _keep(files, name, (settings) {
        // Access that an extension gave up needs a new approval later.
        settings.installed[name] = (source: source, capabilities: manifest.capabilities);
      });
      out.writeln(switch (files.commit) {
        null => '$name: loads from $source, nothing to download',
        final commit when commit == old => '$name: up to date (${_short(commit)})',
        final commit => '$name: updated ${old == null ? '' : '${_short(old)} '}to ${_short(commit)}',
      });
      return 0;
    } finally {
      files.discard();
    }
  }

  void _explain(Set<String> capabilities) {
    if (capabilities.isEmpty) return;
    out.writeln('It can also:');
    for (final capability in capabilities) {
      out.writeln('  - ${capabilityMeaning[capability]} ($capability)');
    }
  }

  bool _agreed(String question) {
    final answer = confirm(question);
    if (answer == null) throw StateError('no terminal to ask on; add --yes to agree');
    if (!answer) out.writeln('nothing changed');
    return answer;
  }

  /// The manifest in [dir], checked: its name becomes a directory name, and
  /// the user must understand each capability.
  Manifest _manifest(Directory dir) {
    final Manifest manifest;
    try {
      manifest = ExtensionSource.fromDir(dir.path).manifest;
    } catch (e) {
      throw StateError('no extension there (it needs extension.json and init.lua): $e');
    }
    if (!_name.hasMatch(manifest.name)) throw StateError('bad extension name ${jsonEncode(manifest.name)}');
    final unknown = manifest.unknownCapabilities;
    if (unknown.isNotEmpty) throw StateError('unknown capabilities ${jsonEncode(unknown)}; update den first');
    return manifest;
  }

  String _directory(String path) {
    final dir = Directory(path);
    if (!dir.existsSync()) {
      throw StateError('no directory "$path"; a git source starts with https://, ssh://, git@ or git:');
    }
    final real = dir.resolveSymbolicLinksSync();
    // den deletes and replaces what is in its own directory.
    final own = Directory(installedDir(dataDir, ''));
    if (own.existsSync() &&
        '$real${Platform.pathSeparator}'.startsWith('${own.resolveSymbolicLinksSync()}${Platform.pathSeparator}')) {
      throw StateError('"$path" belongs to den; install from another directory');
    }
    return real;
  }

  /// The files of [source]: the directory itself, or a fresh checkout next to the installed extensions.
  Future<_Files> _open(String source) async {
    if (!isGitSource(source)) {
      if (!Directory(source).existsSync()) throw StateError('no directory "$source"');
      return _Files(Directory(source), null);
    }
    final (:url, :ref) = parseGitSource(source);
    final parent = Directory(installedDir(dataDir, ''))..createSync(recursive: true);
    final dir = parent.createTempSync('.new-');
    try {
      await _git(['init', '--quiet', dir.path]);
      await _git(['-C', dir.path, 'fetch', '--quiet', '--depth', '1', '--', url, ref ?? 'HEAD']);
      await _git(['-C', dir.path, 'checkout', '--quiet', 'FETCH_HEAD']);
      return _Files(dir, await _commit(dir.path));
    } catch (_) {
      _delete(dir);
      rethrow;
    }
  }

  /// Saves [edit] in the settings and moves a checkout to its place. When one of the two fails, the old files
  /// and the old settings stay. A directory source stays where it is.
  void _keep(_Files files, String name, void Function(Settings settings) edit) {
    final place = Directory(installedDir(dataDir, name));
    final old = Directory('${files.dir.path}.old');
    final isCheckout = files.commit != null;
    if (isCheckout && place.existsSync()) place.renameSync(old.path);
    try {
      if (isCheckout) files.dir.renameSync(place.path);
      Settings.change(dataDir, edit);
    } catch (_) {
      if (isCheckout && place.existsSync()) place.renameSync(files.dir.path);
      if (isCheckout && old.existsSync()) old.renameSync(place.path);
      rethrow;
    }
    _delete(isCheckout ? old : place);
  }

  Future<String?> _commit(String dir) async => Directory('$dir${Platform.pathSeparator}.git').existsSync()
      ? (await _git(['-C', dir, 'rev-parse', 'HEAD'])).trim()
      : null;

  int _reported(int Function() run) {
    try {
      return run();
    } on StateError catch (e) {
      err.writeln('den: ${e.message}');
    } on FileSystemException catch (e) {
      err.writeln('den: $e');
    }
    return 1;
  }

  Future<int> _reportedAsync(Future<int> Function() run, {String prefix = ''}) async {
    try {
      return await run();
    } on StateError catch (e) {
      err.writeln('den: $prefix${e.message}');
    } on FileSystemException catch (e) {
      err.writeln('den: $prefix$e');
    }
    return 1;
  }
}

class _Files {
  final Directory dir;

  /// The commit of a checkout; null for a directory source.
  final String? commit;
  _Files(this.dir, this.commit);

  /// Deletes a checkout that was not moved to its place.
  void discard() {
    if (commit != null) _delete(dir);
  }
}

void _delete(Directory dir) {
  if (dir.existsSync()) dir.deleteSync(recursive: true);
}

String _short(String commit) => commit.substring(0, 7);

/// Splits a git source into the URL and the branch, tag or full commit id
/// after its last `@`. `git:host/path` means `https://host/path`.
({String url, String? ref}) parseGitSource(String source) {
  final url = source.startsWith('git:') ? 'https://${source.substring(4)}' : source;
  final scheme = url.indexOf('://');
  // An `@` before the path is a user name, not a ref.
  final path = scheme < 0 ? url.indexOf(':') : url.indexOf('/', scheme + 3);
  if (path < 0) throw StateError('"$source" names no repository');
  if (url.startsWith('https://') && url.substring(0, path).contains('@')) {
    throw StateError('leave the user and password out of the URL; git asks its credential helper');
  }
  final at = url.indexOf('@', path);
  if (at < 0) return (url: url, ref: null);
  final ref = url.substring(at + 1);
  if (ref.isEmpty || ref.startsWith('-')) throw StateError('bad ref in "$source"');
  return (url: url.substring(0, at), ref: ref);
}

/// Runs git and returns its output. It never asks for a password: with no terminal that would hang.
Future<String> _git(List<String> args) async {
  final environment = {...Platform.environment}
    ..removeWhere((name, _) => const {'GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE'}.contains(name.toUpperCase()));
  final ProcessResult result;
  try {
    result = await Process.run(
      'git',
      args,
      environment: {...environment, 'GIT_TERMINAL_PROMPT': '0'},
      includeParentEnvironment: false,
    );
  } on ProcessException {
    throw StateError('git is not installed');
  }
  if (result.exitCode != 0) throw StateError('git failed: ${'${result.stderr}'.trim()}');
  return '${result.stdout}';
}
