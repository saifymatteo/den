import 'dart:convert';
import 'dart:io';

import 'core/collection.dart';
import 'core/confine.dart' show expandHome;
import 'core/extensions.dart';
import 'core/settings.dart';
import 'core/sources.dart';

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

  /// The extensions that come from an item of [settings].
  List<Extension> _installed(Settings settings) => [
    for (final e in findExtensions(dataDir, settings, home: home))
      if (e.entry != null) e,
  ];

  /// Installs the extension of [argument], or those of its collection: all of them, or only [names]. A git source can
  /// name one itself: `<source>:<directory>`.
  Future<int> install(String argument, [List<String> names = const []]) => _reportedAsync(() async {
    final settings = Settings.read(dataDir);
    final asked = parseInstalled(argument);
    final source = isGitSource(argument) ? _asInstalled(settings, asked.source) : _directory(argument);
    final files = await _open(source);
    try {
      final offer = _offer(files.dir);
      final whole = names.isEmpty && asked.directory == null;
      final chosen = whole
          ? offer.all
          : {
              if (asked.directory case final directory?) ...offer.at(directory),
              for (final name in names) name: offer[name],
            };
      // They share one checkout with the chosen ones, so they move to its commit too.
      final along = files.commit == null ? <String, _Found>{} : _wanted(offer, settings, source)
        ..removeWhere((name, _) => chosen.containsKey(name));

      final from = '$source${files.commit == null ? '' : ' (${_short(files.commit!)})'}';
      const access = 'can read and change the whole session: prompts, tool calls and their results.';
      if (offer.isCollection) out.writeln('From the collection $from. Each extension $access');
      final bundled = {for (final e in ExtensionSource.bundled()) e.manifest.name};
      final others = {for (final e in _installed(settings).where((e) => !_isFrom(e, source))) e.name: e.origin};
      for (final MapEntry(key: name, value: (:manifest, directory: _)) in chosen.entries) {
        final replaces = others[name] ?? (bundled.contains(name) ? 'the bundled "$name"' : null);
        out.writeln(offer.isCollection ? name : '$name from $from');
        if (replaces != null) out.writeln('⚠ It replaces $replaces.');
        if (!offer.isCollection) out.writeln('It $access');
        _explain(manifest.capabilities);
      }
      if (along.isNotEmpty && await _installedCommit(source) != files.commit) {
        out.writeln('It also updates ${along.keys.join(', ')}: the extensions of a collection share their files.');
        await _explainMore(source, along);
      }
      if (!_agreed(chosen.length == 1 ? 'Install it?' : 'Install them?')) return 1;

      _keep(files, source, (settings) {
        final before = _installed(settings);
        // Who installs an extension wants it on, also when the bundled one of that name was off.
        settings.disabled.removeAll(chosen.keys.where((name) => !before.any((e) => e.name == name)));
        for (final name in chosen.keys) {
          // Read again for each name: a drop splits the item of a whole collection.
          for (final e in _installed(settings)) {
            if (e.name == name && !_isFrom(e, source)) _drop(settings, name, e.entry!);
          }
        }
        final entries = settings.installed;
        final all = (source: source, directory: null);
        if (whole) {
          final parts = {
            for (final (:directory, manifest: _) in chosen.values)
              if (directory != null) _part(source, directory),
          };
          entries.removeWhere((entry) => entry.source == source || parts.contains(entry));
        }
        if (entries.contains(all)) return;
        entries.addAll([
          if (whole || !offer.isCollection)
            all
          else
            for (final (:directory, manifest: _) in chosen.values)
              if (_part(source, directory!) case final entry when !entries.contains(entry)) entry,
        ]);
      });
      out.writeln('installed ${chosen.keys.join(', ')}; use /reload in a running den');
      return 0;
    } finally {
      files.discard();
    }
  });

  /// Whether the installed extension [e] comes from [source], or from a directory in it.
  bool _isFrom(Extension e, String source) {
    final (own, other) = (expandHome(e.entry!.source, home), expandHome(source, home));
    return own == other || !isGitSource(source) && own.startsWith('$other/');
  }

  /// The item for the extension in [directory] of the collection [source].
  static Installed _part(String source, String directory) =>
      isGitSource(source) ? (source: source, directory: directory) : (source: '$source/$directory', directory: null);

  /// Takes the extension [name] out of [entry]. When that is a whole collection, the others stay, each with an item of
  /// its own.
  void _drop(Settings settings, String name, Installed entry) {
    final at = settings.installed.indexOf(entry);
    final others = [
      for (final e in _installed(settings))
        if (e.entry == entry && e.name != name)
          _part(entry.source, e.source?.dir?.split(RegExp(r'[/\\]')).last ?? e.name),
    ];
    settings.installed.replaceRange(at, at + 1, others);
  }

  /// Removes the extension [name], or the item [name] of the settings.
  int remove(String name) => _reported(() {
    var unused = const <String>{};
    Settings.change(dataDir, (settings) {
      final before = _checkouts(settings);
      if (_installed(settings).where((e) => e.name == name).firstOrNull?.entry case final entry?) {
        _drop(settings, name, entry);
      } else if (!settings.installed.remove(parseInstalled(name))) {
        throw StateError('"$name" is not installed; to turn off another extension, use /extensions in den');
      }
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

  /// Updates the installed extension [name] with the others of its source, or all extensions.
  /// A source that fails does not stop the others.
  Future<int> update([String? name]) => _reportedAsync(() async {
    final installed = _installed(Settings.read(dataDir));
    final names = <String, Set<String>>{};
    for (final e in installed) {
      names.putIfAbsent(e.entry!.source, () => {}).add(e.name);
    }
    if (name != null) {
      names.removeWhere((_, group) => !group.contains(name));
      if (names.isEmpty) throw StateError('"$name" is not installed');
    }
    if (names.isEmpty) out.writeln('no extensions are installed');
    var code = 0;
    for (final MapEntry(key: source, value: group) in names.entries) {
      final result = await _reportedAsync(() => _updateFrom(source), prefix: '${group.join(', ')}: ');
      if (result != 0) code = result;
    }
    return code;
  });

  /// Updates the extensions of [source] together: all of them, or none.
  Future<int> _updateFrom(String source) async {
    final settings = Settings.read(dataDir);
    final files = await _open(source);
    try {
      final offer = _offer(files.dir);
      final found = _wanted(offer, settings, source);
      final commit = files.commit;
      if (commit == null) {
        for (final name in found.keys) {
          out.writeln('$name: loads from $source, nothing to download');
        }
        return 0;
      }
      if (await _explainMore(source, found)) {
        if (found.length > 1) out.writeln('They share their files: a no leaves ${found.keys.join(', ')} as they are.');
        if (!_agreed(found.length == 1 ? 'Update it?' : 'Update them?')) return 1;
      }
      final old = await _installedCommit(source);
      final before = _before(source)?.extensions.keys ?? offer.extensions.keys;
      final fresh = offer.extensions.keys.where((name) => !before.contains(name) && !found.containsKey(name));
      final whole = settings.installed.contains((source: source, directory: null));
      final gone = whole ? before.where((name) => !offer.extensions.containsKey(name)) : const <String>[];

      // Also for the same commit: the installed files can be damaged.
      _keep(files, source);
      for (final name in found.keys) {
        out.writeln(
          commit == old
              ? '$name: up to date (${_short(commit)})'
              : '$name: updated ${old == null ? '' : '${_short(old)} '}to ${_short(commit)}',
        );
      }
      for (final name in gone) {
        out.writeln('$name: no longer in the collection, so den does not have it any more');
      }
      if (fresh.isNotEmpty) {
        out.writeln('new in the collection: ${fresh.join(', ')}. To add: den install $source ${fresh.join(' ')}');
      }
      return 0;
    } finally {
      files.discard();
    }
  }

  /// What the installed files of [source] have. Null when they are not on this machine, or damaged.
  _Offer? _before(String source) {
    final checkout = checkoutOf(dataDir, source);
    if (checkout == null || !Directory(checkout).existsSync()) return null;
    try {
      return _offer(Directory(checkout));
    } on StateError {
      return null;
    }
  }

  /// The extensions of [offer], the new files of [source], that [settings] name.
  Map<String, _Found> _wanted(_Offer offer, Settings settings, String source) {
    final directories = [
      for (final entry in settings.installed)
        if (entry.source == source) entry.directory,
    ];
    if (directories.contains(null)) return {...offer.all};
    return {for (final directory in directories) ...offer.at(directory!)};
  }

  /// [source] in the form that an installed extension has: `git:host/path` and `https://host/path` are one source.
  String _asInstalled(Settings settings, String source) {
    final wanted = parseGitSource(source);
    final known = settings.installed.map((entry) => entry.source).where(isGitSource);
    return known.where((known) => parseGitSource(known) == wanted).firstOrNull ?? source;
  }

  /// Says which of [found], the new files of the git source [source], want more access than their installed files have,
  /// which the user approved. One that these files do not have is new. Returns whether there is one to ask about.
  Future<bool> _explainMore(String source, Map<String, _Found> found) async {
    final onMachine = await _installedCommit(source) != null;
    final before = _before(source)?.extensions ?? const {};
    var any = false;
    for (final MapEntry(key: name, value: (:manifest, :directory)) in found.entries) {
      // It can have moved to another directory.
      final approved = await _installedCapabilities(source, before[name]?.directory ?? directory);
      final more = manifest.capabilities.difference(approved ?? const {});
      if (more.isEmpty && (approved != null || !onMachine)) continue;
      any = true;
      out.writeln(switch ((approved, onMachine)) {
        (null, true) => '$name is new in the collection.',
        (null, false) => '$name is new on this machine.',
        _ => '$name wants more access.',
      });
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

  /// Moves a checkout of [source] to its place, and saves [edit] of the settings. When one of the two fails, the old
  /// files and the old settings stay.
  void _keep(_Files files, String source, [void Function(Settings settings)? edit]) {
    var unused = const <String>{};
    void save() {
      if (edit == null) return;
      Settings.change(dataDir, (settings) {
        final before = _checkouts(settings);
        edit(settings);
        unused = before.difference(_checkouts(settings));
      });
    }

    final place = checkoutOf(dataDir, source);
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
    for (final entry in settings.installed) ?checkoutOf(dataDir, entry.source),
  };

  /// The commit of the installed files of [source]; null when den does not have them, as on another machine with the
  /// same settings.
  Future<String?> _installedCommit(String source) async {
    final checkout = checkoutOf(dataDir, source);
    return checkout == null ? null : await _commit(checkout);
  }

  /// The capabilities that the extension in [directory] has in the installed commit of [source]; null when it is not
  /// there. An edit of the files does not count: git has the approved ones.
  Future<Set<String>?> _installedCapabilities(String source, String? directory) async {
    if (await _installedCommit(source) == null) return null;
    final path = [?directory, 'extension.json'].join('/');
    try {
      final text = await _git(['-C', checkoutOf(dataDir, source)!, 'show', 'HEAD:$path']);
      return Manifest.fromJson(jsonDecode(text) as Map<String, Object?>).capabilities;
    } catch (_) {
      return null;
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

  /// The extension in [directory] of the collection, by its name.
  Map<String, _Found> at(String directory) {
    if (broken[directory] case final problem?) throw StateError('$directory: $problem');
    for (final MapEntry(key: name, value: found) in extensions.entries) {
      if (found.directory == directory) return {name: found};
    }
    throw StateError(
      'the source has no extension "$directory"; if you had it, run den remove $directory, then try again',
    );
  }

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
