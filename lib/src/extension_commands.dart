import 'dart:convert';
import 'dart:io';

import 'core/collection.dart';
import 'core/confine.dart' show expandHome;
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

/// The names that an extension can have.
final extensionName = RegExp(r'^[a-z0-9][a-z0-9_-]*$');

/// `den list`, `install`, `remove` and the extension part of `update`. Each
/// returns the exit code. A running den sees the result after `/reload`.
class ExtensionCommands {
  ExtensionCommands(this.dataDir, {required this.home, required this.out, required this.err, required this.confirm});

  final String dataDir;

  /// What `~` in a source means; null: unknown.
  final String? home;
  final StringSink out;
  final StringSink err;
  final Confirm confirm;

  int list() => _reported(() {
    for (final e in findExtensions(dataDir, Settings.read(dataDir), home: home).where((e) => !e.hidden)) {
      final state = !e.enabled ? 'off' : (e.problem == null ? 'on' : 'not loaded: ${e.problem}');
      out.writeln('${e.name.padRight(16)} ${state.padRight(4)} ${e.origin}');
    }
    return 0;
  });

  /// Installs the extension of [argument], or those of its collection: all of them, or only [names].
  Future<int> install(String argument, [List<String> names = const []]) => _reportedAsync(() async {
    final settings = Settings.read(dataDir);
    final source = isGitSource(argument) ? _asInstalled(settings, argument) : _directory(argument);
    final files = await _open(source);
    try {
      final offer = _offer(files.dir);
      final chosen = names.isEmpty ? offer.all : {for (final name in names) name: offer[name]};
      // They share one checkout with the chosen ones, so they move to its commit too.
      final along = {
        if (offer.isCollection && files.commit != null)
          for (final name in _collectionOf(settings, source))
            if (!chosen.containsKey(name)) name: _stillThere(offer, settings, name),
      };

      final from = '$source${files.commit == null ? '' : ' (${_short(files.commit!)})'}';
      const access = 'can read and change the whole session: prompts, tool calls and their results.';
      if (offer.isCollection) out.writeln('From the collection $from. Each extension $access');
      final bundled = {for (final e in ExtensionSource.bundled()) e.manifest.name};
      for (final MapEntry(key: name, value: (:manifest, directory: _)) in chosen.entries) {
        final old = settings.installed[name];
        final replaces = old != null && expandHome(old.source, home) != expandHome(source, home)
            ? old.source
            : (old == null && bundled.contains(name) ? 'the bundled "$name"' : null);
        out.writeln(offer.isCollection ? name : '$name from $from');
        if (replaces != null) out.writeln('⚠ It replaces $replaces.');
        if (!offer.isCollection) out.writeln('It $access');
        _explain(manifest.capabilities);
      }
      if (along.isNotEmpty && await _installedCommit(settings, along.keys.first) != files.commit) {
        out.writeln('It also updates ${along.keys.join(', ')}: the extensions of a collection share their files.');
        await _explainMore(settings, along);
      }
      if (!_agreed(chosen.length == 1 ? 'Install it?' : 'Install them?')) return 1;

      _keep(files, source, {...chosen, ...along});
      out.writeln('installed ${chosen.keys.join(', ')}; use /reload in a running den');
      return 0;
    } finally {
      files.discard();
    }
  });

  int remove(String name) => _reported(() {
    if (!Settings.read(dataDir).installed.containsKey(name)) {
      throw StateError('"$name" is not installed; to turn off another extension, use /extensions in den');
    }
    var unused = const <String>{};
    Settings.change(dataDir, (settings) {
      final before = _checkouts(settings);
      settings.installed.remove(name);
      settings.disabled.remove(name);
      settings.enabled.remove(name); // Else a moved extension would ask for its install again.
      unused = before.difference(_checkouts(settings));
    });
    for (final path in unused) {
      _delete(Directory(path));
    }
    out.writeln('removed $name');
    return 0;
  });

  /// Updates the installed extension [name] with the others of its collection, or all extensions.
  /// A source that fails does not stop the others.
  Future<int> update([String? name]) => _reportedAsync(() async {
    final settings = Settings.read(dataDir);
    if (name != null && !settings.installed.containsKey(name)) throw StateError('"$name" is not installed');
    final names = name != null ? [name] : (settings.installed.keys.toList()..sort());
    if (names.isEmpty) out.writeln('no extensions are installed');
    var code = 0;
    final done = <String>{};
    for (final name in names) {
      if (done.contains(name)) continue;
      final (:source, :directory) = settings.installed[name]!;
      final group = directory == null ? [name] : _collectionOf(settings, source);
      done.addAll(group);
      final result = await _reportedAsync(() => _updateFrom(source, group), prefix: '${group.join(', ')}: ');
      if (result != 0) code = result;
    }
    return code;
  });

  /// Updates the extensions [group] of [source] together: all of them, or none.
  Future<int> _updateFrom(String source, List<String> group) async {
    final settings = Settings.read(dataDir);
    final files = await _open(source);
    try {
      final offer = _offer(files.dir);
      // A repository with one extension can become a collection that den has already.
      final names = {...group, if (offer.isCollection) ..._collectionOf(settings, source)};
      final found = {for (final name in names) name: _stillThere(offer, settings, name)};
      if (await _explainMore(settings, found)) {
        if (found.length > 1) out.writeln('They share their files: a no leaves ${found.keys.join(', ')} as they are.');
        if (!_agreed(found.length == 1 ? 'Update it?' : 'Update them?')) return 1;
      }
      final old = {for (final name in names) name: await _installedCommit(settings, name)};
      final fresh = offer.isCollection ? _newIn(offer, settings, group.first) : const <String>[];

      // Also for the same commit: the installed files can be damaged.
      _keep(files, source, found);
      for (final name in names) {
        out.writeln(switch (files.commit) {
          null => '$name: loads from $source, nothing to download',
          final commit when commit == old[name] => '$name: up to date (${_short(commit)})',
          final commit => '$name: updated ${old[name] == null ? '' : '${_short(old[name]!)} '}to ${_short(commit)}',
        });
      }
      if (fresh.isNotEmpty) {
        out.writeln('new in the collection: ${fresh.join(', ')}. To add: den install $source ${fresh.join(' ')}');
      }
      return 0;
    } finally {
      files.discard();
    }
  }

  /// The names that [offer] has and the installed checkout of the extension [name] has not. A machine without
  /// that checkout cannot know what is new.
  List<String> _newIn(_Offer offer, Settings settings, String name) {
    final checkout = checkoutOf(dataDir, name, settings.installed[name]!);
    if (checkout == null || !Directory(checkout).existsSync()) return const [];
    final Set<String> before;
    try {
      before = _offer(Directory(checkout)).extensions.keys.toSet();
    } on StateError {
      return const []; // damaged; the update repairs it
    }
    return offer.extensions.keys
        .where((name) => !before.contains(name) && !settings.installed.containsKey(name))
        .toList();
  }

  /// The extension [name] in [offer], the new files of its source.
  _Found _stillThere(_Offer offer, Settings settings, String name) {
    if (offer.extensions[name] case final found?) return found;
    if (offer.broken[settings.installed[name]!.directory] case final problem?) throw StateError('$name: $problem');
    if (offer.isCollection) {
      throw StateError('"$name" is no longer in the collection; run den remove $name, then try again');
    }
    throw StateError('it has a new name, "${offer.extensions.keys.single}"; install it again');
  }

  /// The installed extensions of the collection [source], sorted.
  List<String> _collectionOf(Settings settings, String source) => [
    for (final MapEntry(key: name, value: entry) in settings.installed.entries)
      if (entry.directory != null && entry.source == source) name,
  ]..sort();

  /// [source] in the form that an installed extension has: `git:host/path` and `https://host/path` are one source.
  String _asInstalled(Settings settings, String source) {
    final wanted = parseGitSource(source);
    final known = settings.installed.values.map((entry) => entry.source).where(isGitSource);
    return known.where((known) => parseGitSource(known) == wanted).firstOrNull ?? source;
  }

  /// Says which of [found] want more access than their installed files have, which the user approved. Returns whether
  /// there is one. A directory needs no approval: the user chose it, and it can change at any time.
  Future<bool> _explainMore(Settings settings, Map<String, _Found> found) async {
    var any = false;
    for (final MapEntry(key: name, value: (:manifest, directory: _)) in found.entries) {
      if (!isGitSource(settings.installed[name]!.source)) continue;
      final approved = await _installedCapabilities(settings, name);
      final more = manifest.capabilities.difference(approved ?? const {});
      if (more.isEmpty) continue;
      any = true;
      out.writeln(approved == null ? '$name is new on this machine.' : '$name wants more access.');
      _explain(more);
    }
    return any;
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

  /// The extensions in [dir]: those of a collection, or the one that [dir] itself is.
  _Offer _offer(Directory dir) {
    final Collection? collection;
    try {
      collection = Collection.at(dir.path);
    } on CollectionError catch (e) {
      throw StateError(e.message);
    }
    if (collection == null) {
      final manifest = _manifest(dir);
      return _Offer({manifest.name: (manifest: manifest, directory: null)});
    }
    final extensions = <String, _Found>{};
    final broken = <String, String>{};
    for (final directory in collection.directories) {
      final Manifest manifest;
      try {
        manifest = _manifest(Directory('${dir.path}${Platform.pathSeparator}$directory'));
      } on StateError catch (e) {
        broken[directory] = e.message;
        continue;
      }
      if (extensions[manifest.name] case final other?) {
        throw StateError('two extensions have the name "${manifest.name}": ${other.directory} and $directory');
      }
      extensions[manifest.name] = (manifest: manifest, directory: directory);
    }
    return _Offer(extensions, isCollection: true, broken: broken);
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
    if (!extensionName.hasMatch(manifest.name)) throw StateError('bad extension name ${jsonEncode(manifest.name)}');
    final unknown = manifest.unknownCapabilities;
    if (unknown.isNotEmpty) throw StateError('unknown capabilities ${jsonEncode(unknown)}; update den first');
    return manifest;
  }

  /// The real path of the directory [path], with `~` for [home], so that machines can share the settings.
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
      throw StateError('"$path" belongs to den; an extension that you put there loads without an install');
    }
    final homeDir = home == null ? null : Directory(home!);
    if (homeDir == null || !homeDir.existsSync()) return real;
    final start = '${homeDir.resolveSymbolicLinksSync()}${Platform.pathSeparator}';
    return real.startsWith(start) ? '~/${real.substring(start.length).replaceAll(r'\', '/')}' : real;
  }

  /// The files of [source]: the directory itself, or a fresh checkout next to the installed extensions.
  Future<_Files> _open(String source) async {
    if (!isGitSource(source)) {
      final dir = Directory(expandHome(source, home));
      if (!dir.isAbsolute) throw StateError('"$source" must be an absolute path or start with ~/');
      if (!dir.existsSync()) throw StateError('no directory "$source"');
      return _Files(dir, null);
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

  /// Saves the extensions [found] of [source] in the settings, and moves a
  /// checkout to its place. When one of the two fails, the old files and the old settings stay.
  void _keep(_Files files, String source, Map<String, _Found> found) {
    var unused = const <String>{};
    void save() => Settings.change(dataDir, (settings) {
      final before = _checkouts(settings);
      for (final MapEntry(key: name, value: (:directory, manifest: _)) in found.entries) {
        // Who installs an extension wants it on, also when the bundled one of that name was off.
        if (!settings.installed.containsKey(name)) settings.disabled.remove(name);
        settings.installed[name] = (source: source, directory: directory);
      }
      unused = before.difference(_checkouts(settings));
    });

    final MapEntry(key: name, value: (:directory, manifest: _)) = found.entries.first;
    final place = checkoutOf(dataDir, name, (source: source, directory: directory));
    if (place == null) {
      save();
    } else {
      final old = Directory('${files.dir.path}.old');
      if (Directory(place).existsSync()) Directory(place).renameSync(old.path);
      try {
        files.dir.renameSync(place);
        save();
      } catch (_) {
        if (Directory(place).existsSync()) Directory(place).renameSync(files.dir.path);
        if (old.existsSync()) old.renameSync(place);
        rethrow;
      }
      unused = {...unused, old.path};
    }
    for (final path in unused) {
      try {
        _delete(Directory(path));
      } on FileSystemException catch (e) {
        // The new files are in place, so this is no failure.
        err.writeln('den: cannot delete old files: $e');
      }
    }
  }

  /// The checkouts that the installed extensions use.
  Set<String> _checkouts(Settings settings) => {
    for (final MapEntry(key: name, value: entry) in settings.installed.entries)
      // den deletes these, so a name in a settings file that someone edited must not lead elsewhere.
      if (extensionName.hasMatch(name)) ?checkoutOf(dataDir, name, entry),
  };

  /// The commit of the installed extension [name]; null when it has no checkout.
  Future<String?> _installedCommit(Settings settings, String name) async {
    final checkout = checkoutOf(dataDir, name, settings.installed[name]!);
    return checkout == null ? null : await _commit(checkout);
  }

  /// The capabilities of the installed commit of the extension [name]. Null when den does not have it, as on another
  /// machine with the same settings. An edit of the files does not count: git has the approved ones.
  Future<Set<String>?> _installedCapabilities(Settings settings, String name) async {
    final entry = settings.installed[name]!;
    final checkout = checkoutOf(dataDir, name, entry);
    if (checkout == null || await _commit(checkout) == null) return null;
    final path = [?entry.directory, 'extension.json'].join('/');
    try {
      final json = jsonDecode(await _git(['-C', checkout, 'show', 'HEAD:$path'])) as Map<String, Object?>;
      return Manifest.fromJson(json).capabilities;
    } catch (_) {
      return null; // damaged; the user approves it again
    }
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

/// An extension in a source; [directory] is its place in a collection, null for the source itself.
typedef _Found = ({Manifest manifest, String? directory});

/// What a source has to install.
class _Offer {
  _Offer(this.extensions, {this.isCollection = false, this.broken = const {}});

  /// The extensions by name.
  final Map<String, _Found> extensions;
  final bool isCollection;

  /// Why den cannot use an extension of the collection, by its directory.
  final Map<String, String> broken;

  String get _problems => [for (final MapEntry(:key, :value) in broken.entries) '$key: $value'].join('; ');

  /// Every extension. Throws when one of them is broken.
  Map<String, _Found> get all => broken.isEmpty ? extensions : throw StateError(_problems);

  _Found operator [](String name) =>
      extensions[name] ??
      (throw StateError(
        'no extension "$name" there; it has: ${extensions.keys.join(', ')}${broken.isEmpty ? '' : ' ($_problems)'}',
      ));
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
