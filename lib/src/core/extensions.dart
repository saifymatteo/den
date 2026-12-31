import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../bundled.g.dart' show bundledExtensions, bundledModules, bundledShared;
import '../lua/host.dart';
import 'collection.dart';
import 'confine.dart' show expandHome;
import 'hooks.dart';
import 'modules.dart';
import 'settings.dart';
import 'sources.dart';

/// What an extension declares in `extension.json`.
class Manifest {
  final String name;

  /// What it does, in one line, for `/extensions`.
  final String? description;

  /// Such as `1.2.0`. When it goes up, den shows the new part of the `CHANGELOG.md` beside it (ADR 0020).
  final String? version;

  /// Host function groups the extension may use: `fs`, `fs:cwd` (fs limited
  /// to the working directory), `env`, `proc`, `http` (`den.http`,
  /// `den.http.open`), `http.serve` (`den.http.serve`), `prompt` (`den.prompt`) and `secrets` (`den.secrets`).
  final Set<String> capabilities;

  /// Whether `fs` means `fs:cwd` while the option `confine_files` is on: its tools take the paths
  /// that the model gives. An extension with files of its own leaves this out. See ADR 0015.
  final bool confinable;

  /// Whether the lists of extensions leave it out: it is there for tests, not for users.
  final bool hidden;

  /// What `/settings` can change, for `den.setting`.
  final List<Option> options;

  Manifest(
    this.name,
    this.capabilities, {
    this.description,
    this.version,
    this.confinable = false,
    this.hidden = false,
    this.options = const [],
  });

  /// The [capabilities] that this den does not know: a typo, or those of a newer den.
  List<String> get unknownCapabilities => [
    for (final c in capabilities)
      if (!capabilityMeaning.containsKey(c)) c,
  ];

  factory Manifest.fromJson(Map<String, Object?> json) => Manifest(
    json['name'] as String,
    {...(json['capabilities'] as List? ?? []).cast<String>()},
    description: json['description'] as String?,
    // Only for release notes, so a wrong one does not stop the extension.
    version: switch (json['version']) {
      final String version => version,
      _ => null,
    },
    confinable: json['confinable'] == true,
    hidden: json['hidden'] == true,
    options: [
      for (final MapEntry(:key, :value) in (json['settings'] as Map? ?? const {}).entries)
        Option.fromJson(key as String, value as Map),
    ],
  );
}

/// The source of one extension: manifest, `init.lua` and modules.
class ExtensionSource {
  final Manifest manifest;
  final String source;

  /// The text of each module of the extension, by the name that `require` takes.
  final Map<String, String> modules;

  /// The same for the modules in `lib/` of its collection. `require` looks in [modules] first.
  final Map<String, String> shared;

  /// Where its files are; null for a bundled one.
  final String? dir;
  ExtensionSource(this.manifest, this.source, this.modules, {this.shared = const {}, this.dir});

  /// Reads `<dir>/extension.json`, `<dir>/init.lua`, the other Lua files of [dir] and the shared modules of its
  /// collection.
  factory ExtensionSource.fromDir(String dir) {
    // An extension there would have the files of all the others as modules.
    if (Collection.at(dir) case final collection?) {
      throw CollectionError('"$dir" is a collection; name the directory of one: ${collection.directories.join(', ')}');
    }
    final manifest = jsonDecode(File('$dir/extension.json').readAsStringSync()) as Map<String, Object?>;
    final source = File('$dir/init.lua').readAsStringSync();
    final shared = Collection.of(dir)?.readShared() ?? const <String, String>{};
    return ExtensionSource(Manifest.fromJson(manifest), source, readModules(dir), shared: shared, dir: dir);
  }

  static List<ExtensionSource> bundled() => [
    for (final MapEntry(:key, value: source) in bundledExtensions.entries)
      if (Manifest.fromJson(jsonDecode(key) as Map<String, Object?>) case final manifest)
        ExtensionSource(manifest, source, bundledModules[manifest.name] ?? const {}, shared: bundledShared),
  ];
}

/// The extensions that den bundled before they moved to a repository of their own (ADR 0022).
const movedExtensions = {
  'agent-messages',
  'agents',
  'changes',
  'herdr',
  'hindsight',
  'meter',
  'redact',
  'session-rename',
  'web',
};

/// The source of the [movedExtensions].
const movedTo = 'git:github.com/saifymatteo/den-extensions';

/// What each capability lets an extension do, as `den install` says it.
const capabilityMeaning = {
  'env': 'read environment variables, secrets included',
  'fs': 'read and write any file',
  'fs:cwd': 'read and write files in the working directory',
  'http': 'use the network',
  'http.serve': 'run a local web server',
  'proc': 'run any command',
  'prompt': 'send prompts to the model',
  'secrets': 'read the keys and tokens of every extension',
};

/// An extension den knows: bundled, installed or from `--extension`.
class Extension {
  final String name;

  /// `bundled`, or the source: a directory or a git source.
  final String origin;

  /// What to load; null when [problem] says why there is nothing.
  final ExtensionSource? source;
  final bool enabled;

  /// The flag that decides [enabled] for this run, so the settings cannot.
  final String? flag;

  /// Why an enabled extension does not load.
  final String? problem;

  /// Whether den bundled it before, and the user had it on and has not installed it. The client tells the user at its
  /// start, so the load gives no warning.
  final bool moved;

  /// The item of the settings that it comes from; null for one that is not installed.
  final Installed? entry;

  Extension(
    this.name,
    this.origin, {
    this.source,
    this.enabled = true,
    this.flag,
    this.problem,
    this.moved = false,
    this.entry,
  });

  bool get loads => enabled && problem == null;

  /// Whether to leave it out of the lists. Only a bundled one can hide: the user must see the others.
  bool get hidden => origin == 'bundled' && source!.manifest.hidden;
}

/// The directory [name] among the installed git extensions.
String installedDir(String dataDir, String name) => [dataDir, 'extensions', name].join(Platform.pathSeparator);

/// The checkout of [source], which all its extensions share. Null for a directory: it loads in place.
String? checkoutOf(String dataDir, String source) {
  if (!isGitSource(source)) return null;
  // A long hash: another source must never get the same place.
  final id = sha256.convert(utf8.encode(source)).toString().substring(0, 32);
  return installedDir(dataDir, 'collection@$id');
}

String _lastName(String path) => path.split(RegExp(r'[/\\]')).lastWhere((part) => part.isNotEmpty, orElse: () => path);

/// The extensions in [root]: the one that it is, or those of the collection there; only [directory] when it is given.
/// [rootName] stands in for the name when [root] cannot tell it. [make] gets the name, the path, and what is there or why that does not load.
List<Extension> _extensionsIn(
  String root,
  String rootName,
  Extension Function(String name, String path, {ExtensionSource? source, String? problem}) make, {
  String? directory,
}) {
  final List<String> paths;
  try {
    final collection = Collection.at(root);
    if (directory != null && !(collection?.directories.contains(directory) ?? false)) {
      return [make(directory, root, problem: 'the source has no extension "$directory" any more')];
    }
    paths = directory != null
        ? [
            [root, directory].join(Platform.pathSeparator),
          ]
        : collection?.paths ?? [root];
  } on CollectionError catch (e) {
    return [make(directory ?? rootName, root, problem: e.message)];
  }
  return [
    for (final path in paths)
      switch (_read(path)) {
        (final source?, _) => make(source.manifest.name, path, source: source),
        (_, final problem) => make(path == root ? rootName : _lastName(path), path, problem: problem),
      },
  ];
}

(ExtensionSource?, String?) _read(String path) {
  try {
    return (ExtensionSource.fromDir(path), null);
  } catch (e) {
    return (null, 'it cannot be read: $e');
  }
}

/// The extensions of [entry], an item of the settings.
List<Extension> _installedFrom(String dataDir, Installed entry, String? home) {
  final checkout = checkoutOf(dataDir, entry.source);
  final root = checkout ?? expandHome(entry.source, home);
  Extension make(String name, String path, {ExtensionSource? source, String? problem}) =>
      Extension(name, entry.source, source: source, problem: problem, entry: entry);

  // Without the files, the settings are all that den knows.
  final name =
      entry.directory ?? _lastName(checkout == null ? entry.source : entry.source.split(RegExp(r'(?<=/.*)@')).first);
  if (!Directory(root).isAbsolute && checkout == null) {
    // Not from the working directory: a repository there could bring code that nobody chose.
    return [make(name, root, problem: '"${entry.source}" must be a git source, an absolute path or start with ~/')];
  }
  if (!Directory(root).existsSync()) {
    final problem = checkout == null ? 'there is no directory $root' : 'its files are missing; run den update $name';
    return [make(name, root, problem: problem)];
  }
  return _extensionsIn(root, name, make, directory: entry.directory);
}

/// The extensions that the user put into the directory of the installed ones: each directory, or link to one, with an
/// `extension.json` or a `collection.json`. The checkouts of den there are left out, also those that no installed
/// extension uses any more: the user did not put them there.
List<Extension> _localExtensions(String dataDir) {
  final root = Directory(installedDir(dataDir, ''));
  if (!root.existsSync()) return const [];
  final dirs = root.listSync().whereType<Directory>().map((dir) => dir.path).toList()..sort();
  return [
    for (final dir in dirs)
      if (_lastName(dir) case final name when !name.startsWith('.') && !name.contains('@') && !_isCheckout(dir))
        if (File('$dir/extension.json').existsSync() || File('$dir/collection.json').existsSync())
          ..._extensionsIn(
            dir,
            name,
            (name, path, {source, problem}) => Extension(name, path, source: source, problem: problem),
          ),
  ];
}

/// Whether `den install` made the git checkout in [dir]: it is at a commit and not on a branch, and names no remote.
bool _isCheckout(String dir) {
  final (head, config) = (File('$dir/.git/HEAD'), File('$dir/.git/config'));
  return head.existsSync() &&
      RegExp(r'^[0-9a-f]{40,}\s*$').hasMatch(head.readAsStringSync()) &&
      !(config.existsSync() && config.readAsStringSync().contains('[remote'));
}

/// Every extension den knows, in load order: bundled, installed, those of [_localExtensions], then
/// [extraDirs]. An installed one replaces a bundled one of the same name; if
/// it cannot load, the bundled one stays. One of [_localExtensions] does the same, but an installed one of its name
/// wins. One of [extraDirs] replaces all. [home] is what a `~` in a source means.
/// [disabled] adds to the names that [settings] turns off. One of the
/// [movedExtensions] that was on is there too, until the user installs it or turns it off.
List<Extension> findExtensions(
  String dataDir,
  Settings settings, {
  required String? home,
  Set<String> disabled = const {},
  List<String> extraDirs = const [],
}) {
  final extra = [
    for (final dir in extraDirs)
      if (ExtensionSource.fromDir(dir) case final source)
        Extension(source.manifest.name, dir, source: source, flag: '--extension'),
  ];
  bool enabled(String name) => !disabled.contains(name) && !settings.disabled.contains(name);
  String? flag(String name) => disabled.contains(name) ? '--disable' : null;

  final chosen = <String, Extension>{};
  final own = <Extension>[];
  void add(Extension e) => own.add(
    chosen[e.name] = Extension(
      e.name,
      e.origin,
      source: e.source,
      enabled: enabled(e.name),
      flag: flag(e.name),
      problem: e.problem,
      entry: e.entry,
    ),
  );
  for (final entry in settings.installed) {
    for (final e in _installedFrom(dataDir, entry, home)) {
      final other = chosen[e.name];
      if (other == null) {
        add(e);
      } else {
        // The first one stays; this one only tells that it is there.
        own.add(
          Extension(
            e.name,
            e.origin,
            enabled: enabled(e.name),
            entry: entry,
            problem: 'its name is taken by the one of ${other.origin}',
          ),
        );
      }
    }
  }
  final installedNames = chosen.keys.toSet();
  for (final e in _localExtensions(dataDir)) {
    if (!installedNames.contains(e.name)) add(e);
  }

  final extraNames = {for (final e in extra) e.name};
  final replaced = {
    ...extraNames,
    for (final e in own)
      if (e.problem == null) e.name,
  };
  return [
    for (final source in ExtensionSource.bundled())
      if (source.manifest.name case final name when !replaced.contains(name))
        Extension(name, 'bundled', source: source, enabled: enabled(name), flag: flag(name)),
    for (final e in own)
      if (!extraNames.contains(e.name)) e,
    for (final name in movedExtensions.where(settings.enabled.contains))
      if (!settings.disabled.contains(name) && !installedNames.contains(name) && !replaced.contains(name))
        Extension(
          name,
          movedTo,
          enabled: enabled(name),
          flag: flag(name),
          problem: 'not built in any more; run den install $movedTo $name',
          moved: true,
        ),
    ...extra,
  ];
}

/// A Lua function registered by an extension.
class Handler {
  final LuaExtension extension;
  final int id;
  Handler(this.extension, this.id);

  Future<Object?> call(List<Object?> args) => extension.call(id, args);
}

class Tool {
  final String name;
  final String description;
  final Object? parameters;
  final Handler run;
  Tool(this.name, this.description, this.parameters, this.run);

  Map<String, Object?> get schema => {'name': name, 'description': description, 'parameters': parameters};
}

class Provider {
  final String name;

  /// Set at registration. The core uses it only while it knows no window of
  /// the current model, from the model list or a `usage` event.
  int contextWindow;
  final Handler stream;

  /// Lists the models a user can pick; null when the provider has no list.
  final Handler? models;
  Provider(this.name, this.contextWindow, this.stream, [this.models]);
}

/// A key an extension can take: without a modifier it would take typed text.
final _keyName = RegExp(r'^(ctrl\+alt\+|ctrl\+|alt\+)[a-z0-9]$');

/// Commands the core runs itself. Extensions cannot register these names.
const coreCommands = {
  'compact': 'Compact the session context now',
  'fork': 'Go on in a copy of this session',
  'name': '<text> — Name the session',
  'new': 'Start a new session',
  'reload': 'Load the extensions and the .env file again',
  'resume': 'Continue another session of this directory',
};

/// Commands the TUI runs itself. Extensions cannot register these names either.
const clientCommands = {
  'changelog': '[extension] — Show what changed in each release',
  'context': 'Show what the model gets',
  'keys': 'Change the key bindings',
  'extensions': 'Turn extensions on or off',
  'model': 'Switch the model',
  'theme': 'Choose the colors',
  'thinking': 'Set the thinking level',
  'tree': 'Go to another point of this session',
  'settings': 'Change the options of den and its extensions',
  'widgets': 'Order, show and hide the widgets',
};

/// Everything the loaded extensions registered.
class Registry {
  final tools = <String, Tool>{};
  final providers = <String, Provider>{};
  final handlers = <Event<Object?>, List<Handler>>{};
  final commands = <String, Handler>{};

  /// The `before_turn` handlers that may run without a turn, to show their text in `/context`.
  final previews = <Handler>{};

  /// Handlers by key, such as `alt+v`.
  final keys = <String, Handler>{};

  /// For clients: `{key, action, description}` of each of [keys].
  final keyInfo = <Map<String, Object?>>[];

  /// The [commands] that also work inside a prompt, not only at its start.
  final inlineCommands = <String>{};

  /// The descriptions of [commands] that gave one.
  final commandDescriptions = <String, String>{};
  final List<LuaExtension> _loaded = [];

  /// Serves the `register` host request of [ext].
  void register(LuaExtension ext, Map<String, Object?> args) {
    final handler = Handler(ext, args['handler'] as int);
    final name = args['name'] as String?;
    switch (args['kind']) {
      case 'tool':
        if (name == null || name.isEmpty) throw HostError('den.tool: name is required');
        if (tools.containsKey(name)) throw HostError('den.tool: tool "$name" already exists');
        tools[name] = Tool(name, args['description'] as String? ?? '', args['parameters'], handler);
      case 'provider':
        if (name == null || name.isEmpty) throw HostError('den.provider: name is required');
        if (providers.containsKey(name)) throw HostError('den.provider: provider "$name" already exists');
        final models = args['models'];
        providers[name] = Provider(
          name,
          (args['context_window'] as num? ?? 0).toInt(),
          handler,
          models is int ? Handler(ext, models) : null,
        );
      case 'command':
        if (name == null || name.isEmpty) throw HostError('den.command: name is required');
        if ([commands, coreCommands, clientCommands].any((taken) => taken.containsKey(name))) {
          throw HostError('den.command: command "$name" already exists');
        }
        final description = args['description'];
        if (description is! String?) throw HostError('den.command: description must be a string');
        commands[name] = handler;
        if (args['inline'] == true) inlineCommands.add(name);
        if (description != null) commandDescriptions[name] = description;
      case 'key':
        if (name == null || !_keyName.hasMatch(name)) {
          throw HostError('den.key: "$name" is no key; use ctrl+, alt+ or both, then a letter or a digit');
        }
        if (keys.containsKey(name)) throw HostError('den.key: key "$name" already exists');
        final (action, description) = (args['action'], args['description']);
        if (action is! String? || description is! String?) {
          throw HostError('den.key: action and description must be strings');
        }
        keys[name] = handler;
        keyInfo.add({
          'key': name,
          'action': action ?? '${ext.name}.$name',
          'description': description ?? 'Key of ${ext.name}',
        });
      case 'event':
        final id = args['event'] as String;
        final event = Event.values.where((e) => e.id == id).firstOrNull;
        if (event == null) throw HostError('den.on: unknown event "$id"');
        handlers.putIfAbsent(event, () => []).add(handler);
        if (args['preview'] == true) previews.add(handler);
      default:
        throw HostError('unknown registration ${args['kind']}');
    }
  }

  /// Removes the tool `args.name` when [ext] registered it.
  void unregister(LuaExtension ext, Map<String, Object?> args) {
    if (tools[args['name']]?.run.extension == ext) tools.remove(args['name']);
  }

  /// Removes everything that [ext] registered, after it failed to load.
  void drop(LuaExtension ext) {
    tools.removeWhere((_, tool) => tool.run.extension == ext);
    providers.removeWhere((_, provider) => provider.stream.extension == ext);
    commands.removeWhere((_, handler) => handler.extension == ext);
    keys.removeWhere((_, handler) => handler.extension == ext);
    previews.removeWhere((handler) => handler.extension == ext);
    for (final list in handlers.values) {
      list.removeWhere((handler) => handler.extension == ext);
    }
    keyInfo.removeWhere((info) => !keys.containsKey(info['key']));
    inlineCommands.removeWhere((name) => !commands.containsKey(name));
    commandDescriptions.removeWhere((name, _) => !commands.containsKey(name));
  }

  /// How many extensions are loaded.
  int get count => _loaded.length;

  void track(LuaExtension ext) => _loaded.add(ext);

  void close() {
    for (final ext in _loaded) {
      ext.close();
    }
    _loaded.clear();
  }
}
