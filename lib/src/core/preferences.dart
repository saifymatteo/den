import 'confine.dart' show homeOf;
import 'core_options.dart';
import 'extension_set.dart';
import 'extensions.dart';
import 'settings.dart';
import 'widgets.dart';

/// The choices of the user that clients read and change: which extensions are on, the options of
/// `/settings` and the places of the widgets. It keeps them in [Settings] and answers the clients.
class Preferences {
  Preferences(this._options, {required this.loaded, required this.reload, required this.send, required this.onError});

  final CoreOptions _options;

  /// The running extensions.
  final ExtensionSet Function() loaded;

  /// Loads the extensions again. Throws when that fails; the old ones stay then.
  final Future<String> Function() reload;

  /// Sends a message to the clients.
  final void Function(Map<String, Object?> message) send;
  final void Function(String message) onError;

  List<Extension> get _extensions => findExtensions(
    _options.dataDir,
    Settings.read(_options.dataDir),
    home: homeOf(_options.env),
    disabled: _options.disabled,
    extraDirs: _options.extensionDirs,
  );

  /// Sends the `extensions` message.
  void sendExtensions() {
    try {
      send({
        'type': 'extensions',
        'extensions': [
          for (final e in _extensions.where((e) => !e.hidden))
            {
              'name': e.name,
              'description': e.source?.manifest.description,
              'origin': e.origin,
              'enabled': e.enabled,
              'flag': e.flag,
              'problem': e.problem,
            },
        ],
      });
    } catch (e) {
      onError('$e');
    }
  }

  /// Saves which extensions are on, then reloads. When the reload fails, the old choice comes back.
  Future<void> setExtensions(Map<Object?, Object?> changes) async {
    String? text;
    try {
      final byName = {for (final e in _extensions) e.name: e};
      for (final name in changes.keys) {
        final extension = byName[name];
        if (extension == null) throw StateError('no extension "$name"');
        if (extension.flag != null) throw StateError('${extension.flag} decides on "$name" in this run');
      }
      void save(bool Function(String name) on) => Settings.change(_options.dataDir, (settings) {
        for (final name in changes.keys.cast<String>()) {
          settings.turn(name, on: on(name));
        }
      });
      save((name) => changes[name] == true);
      try {
        text = await reload();
      } catch (_) {
        save((name) => byName[name]!.enabled);
        rethrow;
      }
    } catch (e) {
      onError('/extensions: $e');
    }
    send({'type': 'command_end', 'name': 'extensions', 'text': text});
  }

  /// Every option that `/settings` can change, with the extension that has it.
  Iterable<(String, Option)> get _all sync* {
    for (final option in denOptions) {
      yield ('den', option);
    }
    for (final e in _extensions.where((e) => e.loads)) {
      for (final option in loaded().optionsOf(e.source!.manifest)) {
        yield (e.name, option);
      }
    }
  }

  /// [option] of [owner] with the names and the defaults that only den knows.
  Option _filled(String owner, Option option) {
    if (option.type == 'tools') {
      final tools = loaded().registry.tools.values;
      return option.withChoices(
        [for (final tool in tools) tool.name],
        byDefault: {
          for (final tool in tools)
            if (tool.facts['top_level'] == true) tool.name: true,
        },
      );
    }
    final from = option.from;
    return from == null ? option : option.withChoices(_namesFrom(from, owner));
  }

  /// The names that den fills the choices of an option of [owner] with; see [Option.from].
  List<String> _namesFrom(String from, String owner) => switch (from) {
    // The extension itself is out: it cannot do without itself.
    'extensions' => [
      for (final e in _extensions)
        if (!e.hidden && e.name != owner) e.name,
    ],
    'providers' => [...loaded().registry.providers.keys],
    _ => throw StateError('no names from "$from"'),
  };

  /// Sends the `settings` message.
  void sendOptions() {
    try {
      final settings = Settings.read(_options.dataDir);
      send({
        'type': 'settings',
        'descriptions': {
          'den': 'The options of den itself',
          for (final e in _extensions)
            if (e.loads) e.name: ?e.source!.manifest.description,
        },
        'settings': [
          for (final (owner, declared) in _all)
            if (_filled(owner, declared) case final option)
              {
                'extension': owner,
                ...option.toJson(),
                'value': switch (settings.valueOf(owner, option)) {
                  // Clients learn only whether there is one.
                  final String secret when option.type == 'secret' => secret.isNotEmpty,
                  final value => value,
                },
              },
        ],
      });
    } catch (e) {
      onError('$e');
    }
  }

  /// The options that [saveOptions] changed, by extension and key. [applyOptions] looks only at these, and not at what
  /// the user wrote into the file.
  final _edited = <(String, String)>{};

  /// Saves [changes], a list of `{extension, key, value}`. Nothing uses them before [applyOptions], except the
  /// choice of top-level tools. Returns whether it saved them; it saves none when one is wrong.
  bool saveOptions(List<Object?> changes) {
    try {
      final next = _checked(changes);
      _edited.addAll([for (final (owner, option) in next.keys) (owner, option.key)]);
      Settings.change(_options.dataDir, (settings) {
        for (final MapEntry(key: (owner, option), :value) in next.entries) {
          settings.setOption(owner, option, value);
        }
      });
      // The transcript follows each change while the menu is open.
      _tellTools(() {
        for (final MapEntry(key: (owner, option), :value) in next.entries) {
          if (option.type == 'tools') loaded().settings.setOption(owner, option, value);
        }
      });
      return true;
    } catch (e) {
      onError('/settings: $e');
      return false;
    }
  }

  /// Runs [change] on the settings in use. When the user has another choice of top-level tools then, the clients get the
  /// tools again.
  void _tellTools(void Function() change) {
    final before = loaded().option(topLevelTools);
    change();
    if (!Option.same(before, loaded().option(topLevelTools))) loaded().registry.onToolsChanged?.call();
  }

  /// For clients: how the calls of each loaded tool show, by name. The choice of the user wins over the extension.
  Map<String, Object?> get toolFacts {
    final chosen = loaded().option(topLevelTools) as Map;
    return {
      for (final tool in loaded().registry.tools.values) tool.name: {...tool.facts, 'top_level': ?chosen[tool.name]},
    };
  }

  /// [changes] by option. Throws [StateError] when one is wrong.
  Map<(String, Option), Object?> _checked(List<Object?> changes) {
    final next = <(String, Option), Object?>{};
    for (final {'extension': owner, 'key': key, 'value': value} in changes.cast<Map<Object?, Object?>>()) {
      final found = _all.where((o) => o.$1 == owner && o.$2.key == key).firstOrNull;
      if (found == null) throw StateError('no setting "$key" of $owner');
      if (!found.$2.accepts(value)) {
        throw StateError('${found.$2.type == 'secret' ? 'the value' : '"$value"'} does not fit ${found.$2.label}');
      }
      next[(found.$1, _filled(found.$1, found.$2))] = value;
    }
    return next;
  }

  /// Applies what [saveOptions] saved, if [saved], and ends the command. Extensions read their options while they load,
  /// so a change of theirs reloads; when that fails, the values of the running extensions come back.
  Future<void> applyOptions({required bool saved}) async {
    String? text;
    var reloaded = false;
    try {
      if (saved) {
        final running = loaded().settings;
        final file = Settings.read(_options.dataDir);
        final changed = [
          for (final (owner, option) in _all)
            if (owner != 'den' && _edited.contains((owner, option.key)))
              if (!Option.same(file.valueOf(owner, option), running.valueOf(owner, option))) (owner, option),
        ];
        _edited.clear();
        if (changed.isEmpty) {
          _tellTools(() => loaded().settings = file);
          text = 'Saved the settings.';
        } else {
          try {
            text = await reload();
            reloaded = true;
          } catch (_) {
            Settings.change(_options.dataDir, (settings) {
              for (final (owner, option) in changed) {
                // The user can have changed it again during the reload.
                if (!Option.same(settings.valueOf(owner, option), file.valueOf(owner, option))) continue;
                settings.setOption(owner, option, running.valueOf(owner, option));
              }
            });
            rethrow;
          }
        }
      }
    } catch (e) {
      onError('/settings: $e');
    }
    // A reload sends the theme itself. Else a client can show other values already, and the file can have another theme.
    if (!reloaded) send({'type': 'theme', ...look});
    send({'type': 'command_end', 'name': 'settings', 'text': text});
  }

  /// The options that a client draws with: the name of the theme, how much the screen moves, icons, and the defaults
  /// that its lists mark.
  Map<String, Object?> get look => {
    for (final key in const ['theme', 'motion', 'icons']) key: loaded().option(key),
    for (final key in const ['model', 'level'])
      'default_$key': switch (loaded().option(key)) {
        lastUsed => null,
        final value => value,
      },
  };

  /// The order and visibility of the widgets, as JSON.
  List<Map<String, Object?>> get places => widgetPlacesJson(loaded().settings.widgets);

  /// Saves [chosen], the order and visibility of the widgets.
  void placeWidgets(Object? chosen) {
    try {
      final next = widgetPlaces(chosen);
      Settings.change(_options.dataDir, (settings) => settings.widgets = next);
      loaded().settings.widgets = next;
    } catch (e) {
      onError('/widgets: $e');
    }
    send({'type': 'widget_places', 'places': places});
  }
}
