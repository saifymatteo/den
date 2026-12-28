import 'dart:convert';
import 'dart:io';

/// An extension that `den install` added. [source] is a git source or an
/// absolute directory; [capabilities] are those the user approved.
typedef Installed = ({String source, Set<String> capabilities});

/// `<data dir>/settings.json`: `disabled` and `enabled`, the names of the
/// extensions the user turned off or on against their default, and `extensions`, the installed ones by name. Keys that den does
/// not know stay in the file.
class Settings {
  final File _file;
  final Map<String, Object?> _json;
  final Set<String> disabled;
  final Set<String> enabled;
  final Map<String, Installed> installed;

  Settings._(this._file, this._json, this.disabled, this.enabled, this.installed);

  /// Throws [StateError] when the file is there but not valid.
  factory Settings.read(String dataDir) {
    final file = File('$dataDir${Platform.pathSeparator}settings.json');
    if (!file.existsSync()) return Settings._(file, {}, {}, {}, {});
    try {
      final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      return Settings._(
        file,
        json,
        {...(json['disabled'] as List? ?? const []).cast<String>()},
        {...(json['enabled'] as List? ?? const []).cast<String>()},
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

  /// Turns the extension [name] on or off. Only a choice against its default
  /// is kept, so any other follows a later den that changes the default.
  void turn(String name, {required bool on, required bool byDefault}) {
    disabled.remove(name);
    enabled.remove(name);
    if (on != byDefault) (on ? enabled : disabled).add(name);
  }

  /// Applies [edit] to the settings as they are now and saves them. Another den
  /// can have changed them since the caller read them.
  static void change(String dataDir, void Function(Settings settings) edit) {
    final settings = Settings.read(dataDir);
    edit(settings);
    settings._write();
  }

  /// Replaces the file in one step. A link stays a link, also when its target
  /// does not exist yet: the file can live in a dotfiles repository.
  void _write() {
    _json['disabled'] = disabled.toList()..sort();
    _json['enabled'] = enabled.toList()..sort();
    _json['extensions'] = {
      for (final name in installed.keys.toList()..sort())
        name: {'source': installed[name]!.source, 'capabilities': installed[name]!.capabilities.toList()..sort()},
    };
    _file.parent.createSync(recursive: true);
    var path = _file.path;
    while (FileSystemEntity.isLinkSync(path)) {
      final target = Link(path).targetSync();
      path = File(target).isAbsolute ? target : '${File(path).parent.path}${Platform.pathSeparator}$target';
    }
    File('$path.new-$pid')
      ..writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(_json)}\n')
      ..renameSync(path);
  }
}
