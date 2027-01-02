import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../lua/host.dart';
import 'capabilities.dart';
import 'confine.dart';
import 'core_options.dart';
import 'dotenv.dart';
import 'extensions.dart';
import 'files.dart';
import 'host_functions.dart';
import 'http.dart';
import 'images.dart';
import 'proc.dart';
import 'settings.dart';

/// One loaded set of extensions, with the processes, the HTTP streams and the
/// temp files they made. `/reload` replaces the whole set.
class ExtensionSet {
  final CoreOptions _options;
  final Map<String, String> _dotenv;
  final registry = Registry();
  final Processes procs;
  final TempFiles temps;
  late final images = ImageStore(_options.dataDir, temps, (id) => core?.imageData(id));
  late final http = HttpStreams(images);

  /// The enabled extensions that did not load, and why.
  final warnings = <String>[];

  /// The extensions that loaded, without the hidden ones: the name, and `bundled` or the source.
  final loadedItems = <Map<String, Object?>>[];

  /// The options that extensions declared, or gave names for, while they loaded, by extension.
  final _declaredOptions = <String, List<Option>>{};

  /// The options of [manifest], then those that the extension declared while it loaded.
  List<Option> optionsOf(Manifest manifest) {
    final declared = {for (final option in _declaredOptions[manifest.name] ?? const <Option>[]) option.key: option};
    return [for (final option in manifest.options) declared.remove(option.key) ?? option, ...declared.values];
  }

  /// Null while the extensions load.
  CoreFunctions? core;

  /// The settings as they were when this set loaded, or when the user last saved a core option.
  Settings settings;

  /// The settings that the extensions see: they change only with a reload.
  final Settings _settingsAtLoad;

  ExtensionSet._(this._options, this._dotenv, this.settings)
    : _settingsAtLoad = settings,
      procs = Processes(_options.env, _dotenv),
      temps = TempFiles(_options.env['TMPDIR'] ?? Directory.systemTemp.path);

  /// The value of the core option [key].
  Object? option(String key) => settings.valueOf('den', denOptions.firstWhere((o) => o.key == key));

  /// Loads the extensions of [findExtensions] that are on. With [skipBroken], one of
  /// the user that fails gives a warning; a bundled one that fails always throws.
  static Future<ExtensionSet> load(CoreOptions options, {required bool skipBroken}) async {
    final dotenv = readDotEnv(options.dataDir, options.env);
    final settings = Settings.read(options.dataDir);
    final loaded = ExtensionSet._(options, dotenv, settings);
    final extensions = findExtensions(
      options.dataDir,
      settings,
      home: homeOf(options.env),
      disabled: options.disabled,
      extraDirs: options.extensionDirs,
    );
    final known = {
      for (final src in ExtensionSource.bundled()) src.manifest.name,
      // Without those of --extension, which hide the others of their name.
      if (options.disabled.isNotEmpty)
        for (final extension in findExtensions(options.dataDir, settings, home: homeOf(options.env))) extension.name,
      // An old resume command and `session-rename` turn these off, installed or not.
      ...movedExtensions,
    };
    final unknown = options.disabled.difference(known);
    if (unknown.isNotEmpty) throw StateError('cannot disable "${unknown.join('", "')}": no such extension');
    try {
      for (final extension in extensions) {
        if (extension.enabled && extension.problem != null && !extension.moved) {
          loaded.warnings.add('extension "${extension.name}" is not loaded: ${extension.problem}');
        }
        if (extension.loads) await loaded._add(extension, skipBroken: skipBroken);
      }
    } catch (_) {
      await loaded.close();
      rethrow;
    }
    return loaded;
  }

  Future<void> _add(Extension extension, {required bool skipBroken}) async {
    final source = extension.source!;
    LuaExtension? partial;
    try {
      final unknown = source.manifest.unknownCapabilities;
      if (unknown.isNotEmpty) {
        final known = capabilityMeaning.keys.join(', ');
        throw LuaError('unknown capabilities ${jsonEncode(unknown)} in extension.json; known: $known');
      }
      final ext = await LuaExtension.load(source.manifest.name, source.source, source.modules, (e, op, args) {
        partial = e;
        return serve(source.manifest, e, op, args);
      }, shared: source.shared);
      registry.track(ext);
      if (!extension.hidden) loadedItems.add({'name': extension.name, 'from': extension.origin});
    } catch (e) {
      if (extension.origin == 'bundled') rethrow;
      if (!skipBroken) throw StateError('extension "${extension.name}": $e');
      warnings.add('extension "${extension.name}" is not loaded: $e');
      if (partial case final ext?) {
        registry.drop(ext);
        await procs.killOf(ext);
        await http.closeAll(ext);
      }
    }
  }

  /// Serves the host function [op] for [ext], after the check of its capabilities. [ext] can be a state that is not
  /// in this set, such as that of a test.
  Future<Object?> serve(Manifest manifest, LuaExtension ext, String op, Map<String, Object?> given) async {
    final (function, args) = checkedCall(
      manifest,
      op,
      given,
      loading: core == null,
      cwd: cwd,
      confineFiles: option('confine_files') == true,
    );
    return function.serve(core, HostCall(this, manifest, ext, args));
  }

  /// The absolute path of [what], a file that the extension of [manifest] names deep inside the arguments of a call. It
  /// passes the same gate as the `path` of a file function.
  String fileOf(Manifest manifest, String what, String path) {
    checkGranted(manifest, what, 'fs');
    final allowed = allowedPath(manifest, path, cwd: cwd, confineFiles: option('confine_files') == true);
    if (allowed == null) throw HostError('$path is outside the working directory');
    return absolutePath(resolvePath(allowed, cwd));
  }

  String get cwd => _options.cwd;

  /// Whether the client can show a form.
  bool get showsForms => _options.forms;

  /// Whether the client can also show a form that no turn waits for.
  bool get showsBackgroundForms => _options.forms && _options.backgroundForms;

  /// The secrets of every extension.
  Map<String, Object?> get secrets => _settingsAtLoad.secrets;

  /// The environment variable [name], or all of them when it is null.
  Object? env(Object? name) => name == null ? {..._dotenv, ..._options.env} : _options.env[name] ?? _dotenv[name];

  Future<Object?> addImage(Object? path) {
    if (path is! String) throw HostError('den.fs.image: path must be a string');
    return images.add(resolvePath(path, cwd));
  }

  /// The value of the option [key] that `extension.json` declares, or that [declaration] declares now. A [declaration]
  /// with only `choices` gives the names for a `list` or `numbers` of `extension.json`.
  Object? setting(Manifest manifest, Object? key, Object? declaration) {
    if (declaration != null) _declare(manifest, key, declaration);
    final option = optionsOf(manifest).where((o) => o.key == key).firstOrNull;
    if (option == null) throw HostError('den.setting: extension.json has no setting "$key"');
    return _settingsAtLoad.valueOf(manifest.name, option);
  }

  void _declare(Manifest manifest, Object? key, Object? declaration) {
    if (core != null) throw HostError('den.setting: declare "$key" while the extension loads');
    if (key is! String || declaration is! Map) throw HostError('den.setting: expected a key and a table');
    final declared = _declaredOptions.putIfAbsent(manifest.name, () => []);
    final inManifest = manifest.options.where((o) => o.key == key).firstOrNull;
    final onlyNames = declaration.length == 1 && declaration.containsKey('choices');
    if (onlyNames && inManifest == null) throw HostError('den.setting: extension.json has no setting "$key"');
    final takesNames = onlyNames && inManifest!.hasNames;
    if (inManifest != null && !takesNames || declared.any((o) => o.key == key)) {
      throw HostError('den.setting: the setting "$key" is there already');
    }
    try {
      declared.add(takesNames ? inManifest.withChoices(declaration['choices']) : Option.fromJson(key, declaration));
    } on FormatException catch (e) {
      throw HostError('den.setting: ${e.message}');
    } on TypeError {
      throw HostError('den.setting: a field of "$key" has the wrong type');
    }
  }

  /// Kills the processes, deletes the temp files they used, closes the streams and closes the Lua states.
  Future<void> close() async {
    await procs.close();
    await temps.delete();
    await http.closeAll();
    registry.close();
  }
}
