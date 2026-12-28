import 'dart:convert';
import 'dart:io';

/// An extension that `den install` added. [source] is a git source or an
/// absolute directory; [capabilities] are those the user approved.
typedef Installed = ({String source, Set<String> capabilities});

/// An option that `/settings` shows. An extension declares its own ones in
/// `extension.json`, the core has [denOptions]. See ADR 0010.
class Option {
  final String key;

  /// `bool`, `text`, `number` (whole), `choice` (one of [choices]), or `model`
  /// (`<provider>/<model>` or `last`; only the core has one).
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
    if (!const ['bool', 'text', 'number', 'choice', 'model'].contains(type)) {
      throw FormatException('setting "$key" has an unknown type: $type');
    }
    final option = Option(
      key,
      type as String,
      json['label'] as String? ?? key,
      description: json['description'] as String?,
      byDefault: json['default'],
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
    'compact_at',
    'number',
    'Compact at (%)',
    byDefault: 80,
    min: 20,
    max: 95,
    description: 'Context use at which den summarizes the session',
  ),
];

/// `<data dir>/settings.json`: `options`, the values of `/settings` by extension and key; `disabled` and `enabled`, the names of the
/// extensions the user turned off or on against their default, and `extensions`, the installed ones by name. Keys that den does
/// not know stay in the file.
class Settings {
  final File _file;
  final Map<String, Object?> _json;
  final Set<String> disabled;
  final Set<String> enabled;
  final Map<String, Installed> installed;
  final Map<String, Map<String, Object?>> _options;

  Settings._(this._file, this._json, this.disabled, this.enabled, this.installed, this._options);

  /// Throws [StateError] when the file is there but not valid.
  factory Settings.read(String dataDir) {
    final file = File('$dataDir${Platform.pathSeparator}settings.json');
    if (!file.existsSync()) return Settings._(file, {}, {}, {}, {}, {});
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
        {
          for (final MapEntry(:key, :value) in (json['options'] as Map? ?? const {}).entries)
            key as String: {...(value as Map).cast<String, Object?>()},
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

  /// The value of [option] of the extension [owner] (`den`: the core). The
  /// default stands in for a value that the option does not accept.
  Object? valueOf(String owner, Option option) {
    final value = _options[owner]?[option.key];
    return option.accepts(value) ? value : option.byDefault;
  }

  /// Sets [option] of [owner]. A value that is the default is not kept, so it
  /// follows a later den that changes the default.
  void setOption(String owner, Option option, Object? value) {
    final values = _options.putIfAbsent(owner, () => {});
    value == option.byDefault ? values.remove(option.key) : values[option.key] = value;
    if (values.isEmpty) _options.remove(owner);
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
    _options.isEmpty ? _json.remove('options') : _json['options'] = _options;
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
