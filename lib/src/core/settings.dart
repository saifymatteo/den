import 'dart:convert';
import 'dart:io';

/// An extension that `den install` added. [source] is a git source or an
/// absolute directory; [capabilities] are those the user approved.
typedef Installed = ({String source, Set<String> capabilities});

/// `<data dir>/settings.json`: `disabled`, the names of the extensions that
/// are off, and `extensions`, the installed ones by name. Keys that den does
/// not know stay in the file.
class Settings {
  final File _file;
  final Map<String, Object?> _json;
  final Set<String> disabled;
  final Map<String, Installed> installed;

  Settings._(this._file, this._json, this.disabled, this.installed);

  /// Throws [StateError] when the file is there but not valid.
  factory Settings.read(String dataDir) {
    final file = File('$dataDir${Platform.pathSeparator}settings.json');
    if (!file.existsSync()) return Settings._(file, {}, {}, {});
    try {
      final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      return Settings._(
        file,
        json,
        {...(json['disabled'] as List? ?? const []).cast<String>()},
        {
          for (final MapEntry(:key, :value) in (json['extensions'] as Map? ?? const {}).entries)
            key as String: (
              source: (value as Map)['source'] as String,
              capabilities: {...(value['capabilities'] as List? ?? const []).cast<String>()},
            ),
        },
      );
    } catch (e) {
      // A cast error is an Error, not an Exception; both mean a wrong file here.
      throw StateError('${file.path} is not valid: $e');
    }
  }

  /// Replaces the file in one step. A link stays a link: the file can live in a dotfiles repository.
  void write() {
    _json['disabled'] = disabled.toList()..sort();
    _json['extensions'] = {
      for (final name in installed.keys.toList()..sort())
        name: {'source': installed[name]!.source, 'capabilities': installed[name]!.capabilities.toList()..sort()},
    };
    _file.parent.createSync(recursive: true);
    final path = _file.existsSync() ? _file.resolveSymbolicLinksSync() : _file.path;
    File('$path.new')
      ..writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(_json)}\n')
      ..renameSync(path);
  }
}
