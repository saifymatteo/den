import 'dart:convert';
import 'dart:io';

import '../bundled.g.dart' show bundledExtensions;
import '../lua/host.dart';

/// What an extension declares in `extension.json`.
class Manifest {
  final String name;

  /// Host function groups the extension may use: `fs`, `fs:cwd` (fs limited
  /// to the working directory), `env`, `proc`, `http` (`den.http`,
  /// `den.http.open`), `http.serve` (`den.http.serve`) and `prompt` (`den.prompt`).
  final Set<String> capabilities;

  Manifest(this.name, this.capabilities);

  factory Manifest.fromJson(Map<String, Object?> json) =>
      Manifest(json['name'] as String, {...(json['capabilities'] as List? ?? []).cast<String>()});
}

/// The source of one extension: manifest plus `init.lua`.
class ExtensionSource {
  final Manifest manifest;
  final String source;
  ExtensionSource(this.manifest, this.source);

  /// Reads `<dir>/extension.json` and `<dir>/init.lua`.
  factory ExtensionSource.fromDir(String dir) {
    final manifest = jsonDecode(File('$dir/extension.json').readAsStringSync()) as Map<String, Object?>;
    return ExtensionSource(Manifest.fromJson(manifest), File('$dir/init.lua').readAsStringSync());
  }

  static List<ExtensionSource> bundled() => [
    for (final MapEntry(key: manifest, value: source) in bundledExtensions.entries)
      ExtensionSource(Manifest.fromJson(jsonDecode(manifest) as Map<String, Object?>), source),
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

/// Events an extension can handle with `den.on`.
const events = {
  'session_start',
  'prompt',
  'before_turn',
  'steer',
  'tool_call',
  'tool_output',
  'tool_result',
  'compact',
  'stop',
  'shutdown',
  'model',
};

/// A key an extension can take: without a modifier it would take typed text.
final _keyName = RegExp(r'^(ctrl\+alt\+|ctrl\+|alt\+)[a-z0-9]$');

/// Commands the core runs itself. Extensions cannot register these names.
const coreCommands = {
  'compact': 'Compact the session context now',
  'name': '<text> — Name the session',
  'new': 'Start a new session',
  'reload': 'Load the extensions and the .env file again',
  'resume': 'Continue another session of this directory',
};

/// Everything the loaded extensions registered.
class Registry {
  final tools = <String, Tool>{};
  final providers = <String, Provider>{};
  final handlers = <String, List<Handler>>{};
  final commands = <String, Handler>{};

  /// Handlers by key, such as `alt+v`.
  final keys = <String, Handler>{};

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
        if (commands.containsKey(name) || coreCommands.containsKey(name)) {
          throw HostError('den.command: command "$name" already exists');
        }
        final description = args['description'];
        if (description is! String?) throw HostError('den.command: description must be a string');
        commands[name] = handler;
        if (description != null) commandDescriptions[name] = description;
      case 'key':
        if (name == null || !_keyName.hasMatch(name)) {
          throw HostError('den.key: "$name" is no key; use ctrl+, alt+ or both, then a letter or a digit');
        }
        if (keys.containsKey(name)) throw HostError('den.key: key "$name" already exists');
        keys[name] = handler;
      case 'event':
        final event = args['event'] as String;
        if (!events.contains(event)) throw HostError('den.on: unknown event "$event"');
        handlers.putIfAbsent(event, () => []).add(handler);
      default:
        throw HostError('unknown registration ${args['kind']}');
    }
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
