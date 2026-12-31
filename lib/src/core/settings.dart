import 'dart:convert';
import 'dart:io';

import 'sources.dart';
import 'widgets.dart';

/// An option that `/settings` shows. An extension declares its own ones in
/// `extension.json`, the core has [denOptions]. See ADR 0010.
class Option {
  final String key;

  /// `bool`, `text`, `number` (whole), `choice` (one of [choices]), `secret` (a
  /// text in `auth.json`, which no client sees; see ADR 0012), `model`
  /// (`<provider>/<model>` or `last`), or `theme` (a name; the client has the list).
  final String type;
  final String label;
  final String? description;
  final Object? byDefault;
  final List<String> choices;

  /// Limits of a `number`.
  final int? min, max;

  const Option(
    this.key,
    this.type,
    this.label, {
    required this.byDefault,
    this.description,
    this.choices = const [],
    this.min,
    this.max,
  });

  /// Throws [FormatException] when the declaration is wrong.
  factory Option.fromJson(String key, Map<Object?, Object?> json) {
    final type = json['type'];
    if (!const ['bool', 'text', 'number', 'choice', 'secret', 'model', 'theme'].contains(type)) {
      throw FormatException('setting "$key" has an unknown type: $type');
    }
    final option = Option(
      key,
      type as String,
      json['label'] as String? ?? key,
      description: json['description'] as String?,
      byDefault: type == 'secret' ? '' : json['default'],
      choices: [...(json['choices'] as List? ?? const []).cast<String>()],
      min: json['min'] as int?,
      max: json['max'] as int?,
    );
    if (!option.accepts(option.byDefault)) throw FormatException('setting "$key" has a wrong default');
    return option;
  }

  bool accepts(Object? value) => switch (type) {
    'bool' => value is bool,
    'number' => value is int && value >= (min ?? value) && value <= (max ?? value),
    'choice' => choices.contains(value),
    'model' => value == lastUsed || value is String && RegExp(r'^[^/]+/.+').hasMatch(value),
    _ => value is String,
  };

  Map<String, Object?> toJson() => {
    'key': key,
    'type': type,
    'label': label,
    'description': ?description,
    'default': byDefault,
    if (choices.isNotEmpty) 'choices': choices,
    'min': ?min,
    'max': ?max,
  };
}

/// The address of the JSON schema [name] in `schemas/`, for the `$schema` of a file. tool/schemas.dart writes them.
String schemaUrl(String name) => 'https://raw.githubusercontent.com/saifymatteo/den/main/schemas/$name.schema.json';

/// The value of a core option that means: as in the last session.
const lastUsed = 'last';

/// The options of the core, under the name `den`.
const denOptions = [
  Option('model', 'model', 'Model', byDefault: lastUsed, description: 'Model of a new den; last: the one used last'),
  Option(
    'level',
    'choice',
    'Thinking level',
    byDefault: lastUsed,
    choices: [lastUsed, 'off', 'minimal', 'low', 'medium', 'high', 'xhigh'],
    description: 'Thinking level of a new den; last: the one used last',
  ),
  Option(
    'theme',
    'theme',
    'Theme',
    byDefault: 'den',
    description: 'Colors of the TUI; /theme shows them while you choose',
  ),
  Option(
    'motion',
    'choice',
    'Motion',
    byDefault: 'full',
    choices: ['full', 'calm', 'off'],
    description: 'How much the TUI moves while the agent works; calm also sends less to a slow terminal',
  ),
  Option('icons', 'bool', 'Icons', byDefault: false, description: 'Icons in the TUI; needs a nerd font'),
  Option(
    'show_loaded',
    'bool',
    'Show what loaded',
    byDefault: true,
    description: 'A new session starts with the version of den and its context files, skills and extensions',
  ),
  Option(
    'compact_at',
    'number',
    'Compact at (%)',
    byDefault: 80,
    min: 20,
    max: 95,
    description: 'Context use at which den summarizes the session',
  ),
  Option(
    'collapse_changelog',
    'bool',
    'Short release notes',
    byDefault: false,
    description: 'After an update, one line for den and each extension in place of what changed',
  ),
  Option(
    'confine_files',
    'bool',
    'Confine file tools',
    byDefault: false,
    description:
        'read, write and edit reach only the working directory. bash is NOT confined: '
        'this guards against mistakes and is no sandbox',
  ),
];

/// The settings in the data dir. `auth.json` holds the values of `secret`
/// options, `{extension: {key: value}}`. `settings.json`: `options`, the values of `/settings` by extension and key; `disabled`, the names of the
/// extensions the user turned off, `enabled` and `moved`, see [enabled] and [movedNoted], `extensions`, the installed ones by name, and `widgets`, the choice of `/widgets`. Keys that den does
/// not know stay in the file.
class Settings {
  final File _file;
  final Map<String, Object?> _json;
  final Set<String> disabled;

  /// The extensions that were on when den still bundled them (ADR 0022). Older dens kept here those that were off by
  /// default, and that the user turned on.
  final Set<String> enabled;

  /// The items of `extensions`, in their order: later ones load later.
  final List<Installed> installed;
  final Map<String, Map<String, Object?>> _options;
  final File _secretsFile;
  final Map<String, Map<String, Object?>> _secrets;
  bool _secretsChanged = false;

  /// The order and visibility of the widgets; one that is not here shows after the others.
  List<WidgetPlace> widgets;

  Settings._(
    this._file,
    this._json,
    this.disabled,
    this.enabled,
    this.installed,
    this._options,
    this._secretsFile,
    this._secrets,
    this.widgets,
  );

  /// Whether [enabled] has the moved extensions that were on by default. False in the settings of an older den.
  bool get movedNoted => _json['moved'] == true;
  set movedNoted(bool noted) => _json['moved'] = noted;

  /// The values of all `secret` options, by `<extension>.<key>`.
  Map<String, Object?> get secrets => {
    for (final MapEntry(key: owner, value: values) in _secrets.entries)
      for (final MapEntry(:key, :value) in values.entries) '$owner.$key': value,
  };

  /// Throws [StateError] when a file is there but not valid.
  factory Settings.read(String dataDir) {
    final file = File('$dataDir${Platform.pathSeparator}settings.json');
    final secretsFile = File('$dataDir${Platform.pathSeparator}auth.json');
    final secrets = _readSecrets(secretsFile);
    if (!file.existsSync()) {
      return Settings._(file, {r'$schema': schemaUrl('settings')}, {}, {}, [], {}, secretsFile, secrets, []);
    }
    try {
      final json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      return Settings._(
        file,
        json,
        {...(json['disabled'] as List? ?? const []).cast<String>()},
        {...(json['enabled'] as List? ?? const []).cast<String>()},
        _readInstalled(json['extensions']),
        {
          for (final MapEntry(:key, :value) in (json['options'] as Map? ?? const {}).entries)
            key as String: {...(value as Map).cast<String, Object?>()},
        },
        secretsFile,
        secrets,
        widgetPlaces(json['widgets']),
      );
    } catch (e) {
      // A cast error is an Error, not an Exception; both mean a wrong file here.
      throw StateError('${file.path} is not valid: $e');
    }
  }

  static List<Installed> _readInstalled(Object? json) => switch (json) {
    null => [],
    Map() => json.values.cast<Map<Object?, Object?>>().map(_readOldInstalled).toList(),
    _ => (json as List).cast<String>().map(parseInstalled).toList(),
  };

  /// Den 0.4 had an object for each extension, `{source, directory}`, by its name.
  static Installed _readOldInstalled(Map<Object?, Object?> json) {
    final (source, directory) = (json['source'] as String, json['directory'] as String?);
    if (directory == null || isGitSource(source)) return (source: source, directory: directory);
    return (source: '$source/$directory', directory: null);
  }

  static Map<String, Map<String, Object?>> _readSecrets(File file) {
    if (!file.existsSync()) return {};
    try {
      return {
        for (final MapEntry(:key, :value) in (jsonDecode(file.readAsStringSync()) as Map).entries)
          if (key != r'$schema') key as String: {...(value as Map).cast<String, Object?>()},
      };
    } catch (_) {
      // The error of the decoder quotes the file, so it stays out.
      throw StateError('${file.path} is not valid JSON of the form {"<extension>": {"<key>": "<value>"}}');
    }
  }

  /// Turns the extension [name] on or off. Only an extension that is off is kept.
  void turn(String name, {required bool on}) => on ? disabled.remove(name) : disabled.add(name);

  /// The value of [option] of the extension [owner] (`den`: the core). The
  /// default stands in for a value that the option does not accept.
  Object? valueOf(String owner, Option option) {
    final value = (option.type == 'secret' ? _secrets : _options)[owner]?[option.key];
    return option.accepts(value) ? value : option.byDefault;
  }

  /// Sets [option] of [owner]. A value that is the default is not kept, so it
  /// follows a later den that changes the default.
  void setOption(String owner, Option option, Object? value) {
    final all = option.type == 'secret' ? _secrets : _options;
    if (option.type == 'secret') _secretsChanged = true;
    final values = all.putIfAbsent(owner, () => {});
    value == option.byDefault ? values.remove(option.key) : values[option.key] = value;
    if (values.isEmpty) all.remove(owner);
  }

  /// Applies [edit] to the settings as they are now and saves them. Another den
  /// can have changed them since the caller read them.
  static void change(String dataDir, void Function(Settings settings) edit) {
    final settings = Settings.read(dataDir);
    edit(settings);
    settings._write();
  }

  void _write() {
    if (_secretsChanged) {
      final schema = _secretsFile.existsSync()
          ? (jsonDecode(_secretsFile.readAsStringSync()) as Map)[r'$schema']
          : null;
      replaceJson(_secretsFile, {r'$schema': ?schema, ..._secrets}, private: true);
    }
    _json['disabled'] = disabled.toList()..sort();
    _json['enabled'] = enabled.toList()..sort();
    installed.isEmpty ? _json.remove('extensions') : _json['extensions'] = installed.map(installedText).toList();
    _options.isEmpty ? _json.remove('options') : _json['options'] = _options;
    widgets.isEmpty ? _json.remove('widgets') : _json['widgets'] = widgetPlacesJson(widgets);
    replaceJson(_file, _json);
  }
}

/// Writes [json] to [file] in one step. A link stays a link, also when its target
/// does not exist yet: the file can live in a dotfiles repository. Only the
/// user can read a [private] file (Windows protects the home directory itself).
void replaceJson(File file, Map<String, Object?> json, {bool private = false}) {
  file.parent.createSync(recursive: true);
  var path = file.path;
  while (FileSystemEntity.isLinkSync(path)) {
    final target = Link(path).targetSync();
    path = File(target).isAbsolute ? target : '${File(path).parent.path}${Platform.pathSeparator}$target';
  }
  final next = File('$path.new-$pid')..writeAsStringSync('');
  try {
    // Before the content: at no time can another user read it.
    if (private && !Platform.isWindows && Process.runSync('chmod', ['600', next.path]).exitCode != 0) {
      throw StateError('cannot protect ${next.path}');
    }
    next
      ..writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(json)}\n')
      ..renameSync(path);
  } catch (_) {
    if (next.existsSync()) next.deleteSync();
    rethrow;
  }
}
