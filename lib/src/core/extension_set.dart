import 'dart:async';
import 'dart:io';

import '../lua/host.dart';
import 'capabilities.dart';
import 'confine.dart';
import 'core_options.dart';
import 'dotenv.dart';
import 'extensions.dart';
import 'files.dart';
import 'http.dart';
import 'images.dart';
import 'proc.dart';
import 'settings.dart';

/// Serves the host functions that need a running core.
typedef CoreFunctions = Future<Object?> Function(LuaExtension ext, String op, Map<String, Object?> args, Registry from);

/// One loaded set of extensions, with the processes, the HTTP streams and the
/// temp files they made. `/reload` replaces the whole set.
class ExtensionSet {
  final CoreOptions _options;
  final Map<String, String> _dotenv;
  final registry = Registry();
  final ImageStore images;
  final HttpStreams http;
  final Processes procs;
  final TempFiles _temps;

  /// The enabled extensions that did not load, and why.
  final warnings = <String>[];

  /// Null while the extensions load.
  CoreFunctions? core;

  /// The settings as they were when this set loaded, or when the user last saved a core option.
  Settings settings;

  /// The settings that the extensions see: they change only with a reload.
  final Settings _settingsAtLoad;

  ExtensionSet._(this._options, this._dotenv, this.images, this.settings)
    : _settingsAtLoad = settings,
      procs = Processes(_options.env, _dotenv),
      http = HttpStreams(images),
      _temps = TempFiles(_options.env['TMPDIR'] ?? Directory.systemTemp.path);

  /// The value of the core option [key].
  Object? option(String key) => settings.valueOf('den', denOptions.firstWhere((o) => o.key == key));

  /// Loads the extensions of [findExtensions] that are on. With [skipBroken], one of
  /// the user that fails gives a warning; a bundled one that fails always throws.
  static Future<ExtensionSet> load(CoreOptions options, {required bool skipBroken}) async {
    final dotenv = readDotEnv(options.dataDir, options.env);
    final settings = Settings.read(options.dataDir);
    final loaded = ExtensionSet._(options, dotenv, ImageStore(options.dataDir), settings);
    final known = {for (final src in ExtensionSource.bundled()) src.manifest.name, ...settings.installed.keys};
    final unknown = options.disabled.difference(known);
    if (unknown.isNotEmpty) throw StateError('cannot disable "${unknown.join('", "')}": no such extension');
    final extensions = findExtensions(
      options.dataDir,
      settings,
      disabled: options.disabled,
      extraDirs: options.extensionDirs,
    );
    try {
      for (final extension in extensions) {
        if (extension.enabled && extension.problem != null) {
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
      final ext = await LuaExtension.load(source.manifest.name, source.source, source.modules, (e, op, args) {
        partial = e;
        return _serve(source.manifest, e, op, args);
      });
      registry.track(ext);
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

  /// Serves the host function [op] for [ext], after the check of its capabilities.
  Future<Object?> _serve(Manifest manifest, LuaExtension ext, String op, Map<String, Object?> given) async {
    final confineFiles = option('confine_files') == true;
    final args = checkedArgs(manifest, op, given, cwd: _options.cwd, confineFiles: confineFiles);
    if (op == 'register') {
      registry.register(ext, args);
      return null;
    }
    if (op == 'unregister') {
      registry.unregister(ext, args);
      return null;
    }
    return switch (op) {
      'setting' => _setting(manifest, args['key']),
      'secrets' => _settingsAtLoad.secrets,
      'platform' => Platform.operatingSystem,
      'executable' => Platform.resolvedExecutable,
      'cwd' => _options.cwd,
      'now' => DateTime.now().millisecondsSinceEpoch,
      'date' => DateTime.now().toIso8601String().substring(0, 10),
      _ when op.startsWith('proc.') => procs.serve(ext, op, args, _options.cwd),
      _ when op.startsWith('http.') => http.serve(ext, op, args),
      'http' => httpRequest(args),
      'env' when args['name'] == null => {..._dotenv, ..._options.env},
      'env' => _options.env[args['name']] ?? _dotenv[args['name']],
      'fs.image' => switch (args['path']) {
        final String path => images.add(resolvePath(path, _options.cwd)),
        _ => throw HostError('den.fs.image: path must be a string'),
      },
      'fs.temp' => _temps.write(ext, args),
      'fs.read' || 'fs.write' || 'fs.list' => serveFiles(_options.cwd, op, args),
      _ => (core ?? (throw HostError('$op does not work while an extension loads')))(ext, op, args, registry),
    };
  }

  Object? _setting(Manifest manifest, Object? key) {
    final option = manifest.options.where((o) => o.key == key).firstOrNull;
    if (option == null) throw HostError('den.setting: extension.json has no setting "$key"');
    return _settingsAtLoad.valueOf(manifest.name, option);
  }

  /// Kills the processes, deletes the temp files they used, closes the streams and closes the Lua states.
  Future<void> close() async {
    await procs.kill();
    await _temps.delete();
    await http.closeAll();
    registry.close();
  }
}
