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
  /// (`<provider>/<model>` or `last`), `theme` (a name; the client has the list), `list` (the names that are off, of
  /// [choices]), or `numbers` (a whole number for each name). See ADR 0035. Only den itself has one of the type
  /// `tools`: a yes or no for each tool. [choices] has the loaded ones, and [byDefault] those with yes (ADR 0045).
  final String type;
  final String label;
  final String? description;
  final Object? byDefault;
  final List<String> choices;

  /// What den fills [choices] with: one of [_sources], or null.
  final String? from;

  /// Limits of a `number`, and of each one of `numbers`.
  final int? min, max;

  const Option(
    this.key,
    this.type,
    this.label, {
    required this.byDefault,
    this.description,
    this.choices = const [],
    this.from,
    this.min,
    this.max,
  });

  static const types = ['bool', 'text', 'number', 'choice', 'secret', 'model', 'theme', ..._withNames];
  static const _withNames = ['list', 'numbers'];
  static const _sources = ['extensions', 'providers'];

  /// Throws [FormatException] when the declaration is wrong. [ofDen]: it comes from the core, not from an extension.
  factory Option.fromJson(String key, Map<Object?, Object?> json, {bool ofDen = false}) {
    final type = json['type'];
    final isKnown = types.contains(type) || ofDen && type == 'tools';
    if (!isKnown) throw FormatException('setting "$key" has an unknown type: $type');
    final from = json['from'];
    if (from != null && !_sources.contains(from)) throw FormatException('setting "$key" has an unknown from: $from');
    if (from != null && !_withNames.contains(type)) {
      throw FormatException('setting "$key" cannot have from: its type is $type');
    }
    final byDefault = switch (emptyTableAs('$type', json['default'])) {
      _ when type == 'secret' => '',
      final Map<Object?, Object?> numbers when from == 'providers' => _oneForEachProvider(numbers),
      final value => value,
    };
    final option = Option(
      key,
      type as String,
      json['label'] as String? ?? key,
      description: json['description'] as String?,
      byDefault: byDefault,
      choices: _names(json['choices']),
      from: from as String?,
      min: json['min'] as int?,
      max: json['max'] as int?,
    );
    if (!option.accepts(option.byDefault)) throw FormatException('setting "$key" has a wrong default');
    return option;
  }

  /// The names in [json], each once. Throws [TypeError] when it is no list of texts.
  static List<String> _names(Object? json) => [
    ...{...(emptyTableAs('list', json) as List? ?? const []).cast<String>()},
  ];

  /// [value] for an option of [type]. Lua has one empty table for a list and an object, so an empty one of the wrong
  /// kind becomes the right one.
  static Object? emptyTableAs(String type, Object? value) => switch (type) {
    'list' when value is Map && value.isEmpty => const <String>[],
    'numbers' when value is List && value.isEmpty => const <String, int>{},
    _ => value,
  };

  /// This option with [names] as its [choices], and with another default when [byDefault] is there. Throws [TypeError]
  /// when the names are no list of texts.
  Option withChoices(Object? names, {Object? byDefault}) => Option(
    key,
    type,
    label,
    description: description,
    byDefault: byDefault ?? this.byDefault,
    choices: _names(names),
    from: from,
    min: min,
    max: max,
  );

  /// Whether the option has a row for each name.
  bool get hasNames => _withNames.contains(type);

  bool _inLimits(Object? value) => value is int && value >= (min ?? value) && value <= (max ?? value);

  bool accepts(Object? value) => switch (type) {
    'bool' => value is bool,
    'number' => _inLimits(value),
    'list' => value is List && value.every((name) => name is String && name.isNotEmpty),
    'numbers' => value is Map && value.entries.every((e) => e.key is String && e.key != '' && _inLimits(e.value)),
    'tools' => value is Map && value.entries.every((e) => e.key is String && e.key != '' && e.value is bool),
    'choice' => choices.contains(value),
    'model' => value == lastUsed || value is String && RegExp(r'^[^/]+/.+').hasMatch(value),
    _ => value is String,
  };

  /// The value that [saved] in the file means. An older den kept several names as a text, such as `a, b` or `a=1, b=2`.
  /// A wrong entry of several names is left out. The default stands in for any other value that the option does not
  /// accept.
  Object? read(Object? saved) {
    final value = switch (type) {
      'list' when saved is String => [
        for (final name in saved.split(RegExp(r'[^\w.-]+')))
          if (name.isNotEmpty) name,
      ],
      'numbers' when saved is String => {
        for (final entry in RegExp(r'([^\s=,]+)\s*=\s*(\d+)\s*(?=,|$)').allMatches(saved))
          if (int.tryParse(entry[2]!) case final number? when _inLimits(number)) entry[1]!: number,
      },
      'list' when saved is List => [
        for (final name in saved)
          if (accepts([name])) name,
      ],
      'numbers' when saved is Map => {
        for (final MapEntry(:key, value: number) in saved.entries)
          if (accepts({key: number})) key: number,
      },
      // The file has only what the user changed.
      'tools' => {
        ...byDefault as Map<Object?, Object?>,
        if (saved is Map)
          for (final MapEntry(:key, value: on) in saved.entries)
            if (accepts({key: on})) key: on,
      },
      _ => saved,
    };
    if (!accepts(value)) return byDefault;
    return type == 'numbers' && from == 'providers' ? _oneForEachProvider(value as Map) : value;
  }

  /// [numbers] with `openai/` as `openai`: both mean all models of the provider. The one with the `/` wins, because only
  /// the user can have typed it.
  static Map<Object?, Object?> _oneForEachProvider(Map<Object?, Object?> numbers) {
    bool endsWithSlash(Object? name) => '$name'.length > 1 && '$name'.indexOf('/') == '$name'.length - 1;
    return {
      for (final MapEntry(key: name, value: number) in numbers.entries)
        if (!endsWithSlash(name)) name: number,
      for (final MapEntry(key: name, value: number) in numbers.entries)
        if (endsWithSlash(name)) '$name'.substring(0, '$name'.length - 1): number,
    };
  }

  /// What the file keeps of [value]: null when it is the default, and of `tools` only those that differ from it. den
  /// does not know the default of a tool that is not loaded, so that one stays only when [saved], the value in the file,
  /// has it: else it can be the default of a tool that went away while the menu was open.
  Object? toSave(Object? value, {required Object? saved}) {
    if (type == 'tools') {
      bool isChosen(Object? name, Object? on) =>
          choices.contains(name) ? on != ((byDefault as Map)[name] ?? false) : saved is Map && saved.containsKey(name);
      final changed = {
        for (final MapEntry(key: name, value: on) in (value as Map).entries)
          if (isChosen(name, on)) name: on,
      };
      return changed.isEmpty ? null : changed;
    }
    return same(value, byDefault) ? null : value;
  }

  /// Whether [a] and [b] are the same value: the order of names does not count.
  static bool same(Object? a, Object? b) => switch ((a, b)) {
    (final List<Object?> a, final List<Object?> b) => a.toSet().length == b.toSet().length && a.every(b.contains),
    (final Map<Object?, Object?> a, final Map<Object?, Object?> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value),
    _ => a == b,
  };

  Map<String, Object?> toJson() => {
    'key': key,
    'type': type,
    'label': label,
    'description': ?description,
    'default': byDefault,
    if (choices.isNotEmpty) 'choices': choices,
    'from': ?from,
    'min': ?min,
    'max': ?max,
  };
}

/// The address of the JSON schema [name] in `schemas/`, for the `$schema` of a file. tool/schemas.dart writes them.
String schemaUrl(String name) => 'https://raw.githubusercontent.com/saifymatteo/den/main/schemas/$name.schema.json';

/// The value of a core option that means: as in the last session.
const lastUsed = 'last';

/// The key of the core option for the tools whose calls always show.
const topLevelTools = 'top_level_tools';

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
    topLevelTools,
    'tools',
    'Top-level tools',
    byDefault: <String, bool>{},
    description: 'Tools whose calls always show, at the left edge of a tool group',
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

  /// The value of [option] of the extension [owner] (`den`: the core). See [Option.read].
  Object? valueOf(String owner, Option option) =>
      option.read((option.type == 'secret' ? _secrets : _options)[owner]?[option.key]);

  /// Sets [option] of [owner]. A value that is the default is not kept, so it
  /// follows a later den that changes the default. See [Option.toSave].
  void setOption(String owner, Option option, Object? value) {
    final all = option.type == 'secret' ? _secrets : _options;
    if (option.type == 'secret') _secretsChanged = true;
    final values = all.putIfAbsent(owner, () => {});
    final kept = option.toSave(value, saved: values[option.key]);
    kept == null ? values.remove(option.key) : values[option.key] = kept;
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
