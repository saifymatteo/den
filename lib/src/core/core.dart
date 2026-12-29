import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../lua/host.dart';
import 'confine.dart';
import 'dotenv.dart';
import 'event_log.dart';
import 'extensions.dart';
import 'history.dart';
import 'http.dart';
import 'images.dart';
import 'meter.dart';
import 'proc.dart';
import 'settings.dart';
import 'widgets.dart';

const systemPrompt =
    '''You are an agent working in a project directory. Use the tools to inspect and change it. Decide the workflow yourself. Be brief.''';

/// The request that ends the messages of a summary call.
const compactPrompt =
    '''Summarize the conversation above for yourself, so that you can continue the work from the summary alone. Keep the task, decisions, changed files, open steps and facts you will need. Be brief.''';

/// Why a session has no provider yet, and what to do.
const _noProvider =
    'no model is selected; use /model to choose one. '
    'To set up a provider, run `claude auth login`, or add one to ~/.den/providers.json and use /reload';

/// Thinking levels, from least to most reasoning. Each provider maps them to its API.
const thinkingLevels = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh'];

/// How long [Core.terminate] waits for the running turn and the `stop` handlers.
const terminateTimeout = Duration(seconds: 5);

/// How long [Core.close] waits for the `shutdown` handlers.
const shutdownTimeout = Duration(seconds: 3);

class CoreOptions {
  final String dataDir;

  /// The working directory, absolute.
  final String cwd;

  /// Name of the provider to use. Must be registered by an extension.
  final String? provider;

  /// Directories of extra extensions, loaded after the bundled ones.
  final List<String> extensionDirs;

  /// Environment of the processes, and visible to extensions through `den.env`; the `.env` file of
  /// [dataDir] adds the variables it does not set.
  final Map<String, String> env;

  /// Session id or log path to continue. Null starts a new session.
  final String? resume;

  /// Model name for the provider, sent as `model` in each request. Null: the provider's default.
  final String? model;

  /// Names of extensions that do not load in this run, such as `den-look`. The settings can turn off more.
  final Set<String> disabled;

  /// True when a person drives the session (the TUI); false for `den -p`. Extensions get it in
  /// `session_start`, so one that claims the terminal (herdr) can stay quiet in a headless run.
  final bool interactive;

  /// The thinking level to start on. Null: the one of the session or of `/settings`.
  final String? level;

  /// The only tools the model gets. Null: all.
  final Set<String>? tools;

  /// Holds `sessions/`, the event logs. Default: [dataDir].
  final String sessionDir;

  CoreOptions({
    required this.dataDir,
    required String cwd,
    this.provider,
    this.resume,
    this.model,
    this.extensionDirs = const [],
    this.disabled = const {},
    this.interactive = false,
    this.level,
    this.tools,
    String? sessionDir,
    Map<String, String>? env,
  }) : cwd = absolutePath(cwd),
       sessionDir = sessionDir ?? dataDir,
       env = env ?? Platform.environment;
}

/// The core: runs the agent loop and talks to clients through the client
/// protocol. Clients send messages with [send] and read [messages].
///
/// Client to core: `{type: prompt, text}`, `{type: command, name, args}`
/// (`/compact`, `/new`, `/fork`, `/name`, `/reload` and `/resume <id>` are core commands; extensions add others with
/// `den.command`), `{type: cancel}` (stops the running turn and kills its processes),
/// `{type: key, key}` (runs the handler of a key from the `keys` list, whatever key the user pressed for it),
/// `{type: level, level}` (sets the thinking level from the next provider call),
/// `{type: model, provider, model}` (switches both from the next turn; model null:
/// the provider's default), `{type: sessions}` (asks for the sessions to resume),
/// `{type: models}` (asks for the models of every provider), `{type: commands}`
/// (asks for the command names), `{type: extensions}` (asks for the extensions), `{type: extensions, set: {name: bool}}`
/// (turns extensions on or off in the settings and reloads; answers with `command_end`),
/// `{type: context}` (asks for what the model gets), `{type: tree}` (asks for the entries of all branches),
/// `{type: tree, go: id, summarize: bool}` (goes to an entry; answers with `session` and `command_end`), `{type: settings}` (asks for the options), `{type: settings, set: [{extension, key, value}]}` (saves options,
/// and reloads when one of an extension changed; answers with `command_end`),
/// `{type: widgets, set: [{id, visible}]}` (saves the order and visibility of the widgets; answers with `widget_places`).
/// Core to client: `session` {id, log, provider (null: none selected yet), model, level, name, cwd, branch,
/// status, status_positions, status_colors, style, widgets, widget_places, keys, meter, warnings} (model, name and branch can be null;
/// also after `/new`; after `/resume`, `/fork` and `/tree` with `transcript`, the entries of the
/// active branch; after `/tree` to a prompt with `draft`, its text), `sessions` {sessions: [{id, label, ts}]} (last used first), `models` {models: [{provider, model, name,
/// context_window}]} (model null: a provider without a list, at its default; name and context_window only when
/// known), `model` {provider, model, level, context_window} after a change of the provider, model or thinking
/// level (context_window only when the model list gave one), `name` {name} after `/name`,
/// `status` {id, text, position, color} (text null removes the item and has no position;
/// color is `#rrggbb` when the extension gave one),
/// `widget` {id, widget} (id: `<extension>/<id>`; widget: see [checkWidget], null removes it; `session` has all
/// as `widgets` {id: widget}), `widget_places` {places: [{id, visible}]} (the choice of the user, in order),
/// `style` {style: {section: {field: value}}} (all sections set so far; `session` has `style` too),
/// `keys` {keys: [{key, action, description}]} after `/reload`: the keys that extensions take, such as `alt+v`
/// (`session` has them too; action: the name for `keybindings.json`),
/// `insert` {text} (text to put into the input at the cursor),
/// `prompt` {text, label, from, notes, request, steered} when a prompt enters the history (label: what to show for
/// a long text; notes: what extensions added to it; request: the part of an extension's prompt that the user typed;
/// from: the extension that sent it; received: a client sent it, but it is a message that `from` received; steered: the running turn took it, so it has no `turn_end` of its own),
/// `text_delta` {text}, `thinking_delta` {text},
/// `tool_call` {id, name, input}, `tool_output` {id, text} (partial output of
/// a running tool), `tool_result` {id, content, is_error, images} (images: references
/// `{id, media_type}` to files in `<data dir>/images`, when the result has any),
/// `meter` {used, limit} after each provider reply, `turn_end` {text} (text null: the turn failed),
/// `compact` {from, to, summary, before, after, prompts, tool_calls} after a compaction (the used tokens before
/// and after it, and what the summary replaces), `command_end` {name, text, prompted, failed} (prompted: the
/// command sent a prompt, so a turn follows; failed: a `command` message failed, and an `error` says why),
/// `commands` {commands: [name]} (core and extension commands, sorted, without `/`),
/// `extensions` {extensions: [{name, origin, enabled, flag, problem}]} (flag: the command-line flag that decides
/// `enabled`; problem: why an enabled one does not load; both can be null),
/// `tree` {nodes: [{id, parent, kind, text, tool}], leaf} (kind: `prompt`, `note` (a prompt of an extension),
/// `reply`, `tool`, `compact` or `branch`; leaf: the node the session is at),
/// `context` {parts: [{title, text, tokens}], sent, meter} (tokens: an estimate; sent false: no turn ran yet, so
/// what some extensions add is not known),
/// `settings` {settings: [{extension, key, type, label, description, default, choices, min, max, value}]}
/// (extension `den`: the core; value of a `secret`: whether it is set; see [Option]),
/// `error` {message} (also a problem that ends nothing, such as a handler that failed).
class Core {
  final CoreOptions options;

  /// The log of the current session. `/new` replaces it.
  EventLog get log => _log;
  EventLog _log;

  /// The loaded extensions. `/reload` replaces them.
  _Loaded _loaded;
  Registry get registry => _loaded.registry;
  Processes get _procs => _loaded.procs;
  HttpStreams get _http => _loaded.http;

  /// The provider of the next call. A `model` client message switches it. Null
  /// until the user of a TUI chooses one.
  Provider? get provider => _provider;
  Provider? _provider;
  final _out = StreamController<Map<String, Object?>>.broadcast();
  Future<void> _queue = Future.value();

  /// Work of [_enqueue] that has not started.
  var _pending = 0;

  /// Prompts that the running turn may take, oldest first.
  final _waiting = <_Prompt>[];

  /// Whether an extension sent a prompt since the running command started.
  var _prompted = false;

  /// Whether the running command failed.
  var _failed = false;

  /// Whether the client cancelled the running turn. False between turns.
  var _cancelled = false;
  final _stops = <Future<void>>[];

  /// Status items by id, as set with `den.ui.status`.
  final _status = <String, String>{};

  /// Position of each status item: `left`, `right` or `bar`.
  final _statusPositions = <String, String>{};
  final _statusColors = <String, String>{};

  /// The widgets of `den.ui.widget` by `<extension>/<id>`, as [checkWidget] gives them.
  final _widgets = <String, Map<String, Object?>>{};

  /// The look sections set with `den.ui.style`; a later call replaces a section.
  final _style = <String, Map<String, Object?>>{};

  /// The model and thinking level of the next provider call. A resumed session
  /// starts on its last `model` entry.
  String? _model;
  String _level = 'medium';

  /// The context window of the current model, from the model list or the
  /// last `usage` event. Null: the provider's registered window.
  int? _window;
  int get _contextWindow => _window ?? provider?.contextWindow ?? 0;

  /// Whether the current session continues an old log, by `--continue`,
  /// `--resume` or `/resume`; [info] then holds the transcript.
  bool _resumed = false;

  /// The model list of each provider, once it was asked for.
  final _lists = <String, List<Map<String, Object?>>>{};

  /// Collects the events of the provider call that is running.
  void Function(Map<String, Object?> event)? _emit;

  Core._(this.options, this._log, this._loaded, this._provider);

  /// Loads the bundled and extra extensions, selects the provider and opens a
  /// session, or continues [CoreOptions.resume]. Throws [StateError] when the
  /// session is missing, or the provider: the one the caller names, or any in a
  /// headless run. An interactive session starts without one, with a warning.
  static Future<Core> start(CoreOptions options) async {
    final loaded = await _Loaded.load(options, skipBroken: true);
    final registry = loaded.registry;
    final Core core;
    try {
      final resume = options.resume;
      // Without --provider, a session continues on its own last model, and a
      // new session on the last model of the newest session (as pi does).
      final previous = resume == null && options.provider == null ? EventLog.lastModel(options.sessionDir) : null;
      final log = resume == null ? EventLog.create(options.sessionDir) : EventLog.open(options.sessionDir, resume);
      final fixed = previous == null && (resume != null || options.provider != null)
          ? null
          : _modelNamed(loaded.option('model') as String, previous);
      final last = _lastModel(log) ?? fixed ?? previous;
      final known = registry.providers.keys.join(', ');
      // A session that never set a model still names its provider at its start.
      final started = log.entries.firstOrNull?['data'];
      final name = options.provider ?? last?['provider'] ?? (started is Map ? started['provider'] : null);
      final provider = registry.providers[name];
      final canWait = options.interactive && options.provider == null;
      if (name == null && !canWait) {
        log.close();
        throw StateError('no provider selected; use --provider <name> (known: $known)');
      }
      if (provider == null && !canWait) {
        log.close();
        // The extension that has the provider may be the one that did not load.
        final skipped = [for (final warning in loaded.warnings) '\n$warning'].join();
        final from = options.provider != null
            ? ''
            : ' (from ${fixed == null ? 'the last session' : '/settings'}; use --provider <name>)';
        throw StateError('unknown provider "$name"$from; known: $known$skipped');
      }
      core = loaded.core = Core._(options, log, loaded, provider);
      core._model = options.model;
      core._restoreModel(last, log.warnings, keepModel: true);
      final level = loaded.option('level') as String;
      if (resume == null && level != lastUsed) core._level = level;
      core._level = options.level ?? core._level;
      if (provider == null) log.warnings.add(_noProvider);
      log.warnings.addAll(loaded.warnings);
    } catch (_) {
      await loaded.close();
      rethrow;
    }
    await core._startSession(resumed: options.resume != null);
    return core;
  }

  /// The option value [model] (`provider/model`) as the data of a `model` entry, with what
  /// [previous] knows of the same model. Null for [lastUsed].
  static Map<Object?, Object?>? _modelNamed(String model, Map<Object?, Object?>? previous) {
    if (model == lastUsed) return null;
    final slash = model.indexOf('/');
    final (provider, name) = (model.substring(0, slash), model.substring(slash + 1));
    final same = previous?['provider'] == provider && previous?['model'] == name;
    return {
      'provider': provider,
      'model': name,
      'level': previous?['level'],
      if (same) 'context_window': previous!['context_window'],
    };
  }

  /// The data of the last `model` entry of [log], or null.
  static Map<Object?, Object?>? _lastModel(EventLog log) =>
      log.path.lastWhere((e) => e['type'] == EntryType.model, orElse: () => {})['data'] as Map?;

  /// Continues on the provider, model and level of [last], the data of a
  /// `model` entry, if any. With [keepModel], a model already set wins, and the
  /// provider stays with it. A provider that is no longer registered gives a
  /// warning; the current provider stays.
  void _restoreModel(Map<Object?, Object?>? last, List<String> warnings, {bool keepModel = false}) {
    if (last == null) return;
    if (thinkingLevels.contains(last['level'])) _level = last['level'] as String;
    if (keepModel && _model != null) return;
    final name = last['provider'];
    final next = registry.providers[name];
    if (name != null && next == null) {
      warnings.add(
        'provider "$name" of the last model is not loaded${_provider == null ? '' : '; staying on ${_provider!.name}'}',
      );
      return;
    }
    if (next != null) _provider = next;
    _model = last['model'] as String?;
    final window = last['context_window'];
    _window = window is int && window > 0 ? window : null;
  }

  /// The data of a `model` entry for the current model.
  Map<String, Object?> get _modelData => {
    'provider': _provider?.name,
    'model': _model,
    'level': _level,
    'context_window': ?_window,
  };

  /// Appends the `session_start` entry and fires the `session_start` hooks. A
  /// new session on a known model logs it too, so the next start finds it.
  Future<void> _startSession({required bool resumed, String? forkedFrom}) async {
    _resumed = resumed;
    log.append(EntryType.sessionStart, {
      'cwd': options.cwd,
      'provider': _provider?.name,
      if (resumed) 'resumed': true,
      'forked_from': ?forkedFrom,
    });
    if (!resumed && _model != null) log.append(EntryType.model, _modelData);
    await _fireSessionStart(resumed: resumed);
  }

  Future<void> _fireSessionStart({required bool resumed}) async {
    _contributions = null;
    final payload = _sessionStart(resumed: resumed);
    await _fireEach('session_start', (extension) => {...payload, 'records': _recordsOf(extension)});
    await _fire('meter', _meter);
  }

  Map<String, int> get _meter => meter(log.path, _contextWindow);

  /// Tells the clients and the extensions how full the context is.
  Future<void> _sendMeter() async {
    _out.add({'type': 'meter', ..._meter});
    await _fire('meter', _meter);
  }

  /// What [extension] wrote with `den.record` on the active branch, oldest first.
  List<Object?> _recordsOf(String extension) => [
    for (final entry in log.path)
      if (entry['type'] == EntryType.record && (entry['data'] as Map)['extension'] == extension)
        (entry['data'] as Map)['data'],
  ];

  Map<String, Object?> _sessionStart({required bool resumed}) => {
    'session_id': log.sessionId,
    'cwd': options.cwd,
    'interactive': options.interactive,
    'data_dir': Directory(options.dataDir).absolute.path,
    'resumed': resumed,
    'provider': _provider?.name,
    'model': _model,
    'level': _level,
    // The derived history of a resumed session; empty for a new one.
    'history': resumed ? deriveHistory(log.path) : <Object?>[],
  };

  /// `/reload`: loads every extension and the `.env` file again; the session
  /// goes on. The new set loads before the old one stops, so a broken
  /// extension throws here and changes nothing. Returns a line for the client.
  Future<String> _reload() async {
    final _Loaded next;
    try {
      next = await _Loaded.load(options, skipBroken: false);
    } catch (e) {
      throw StateError('$e; the old extensions stay');
    }
    final nextProvider = next.registry.providers[_provider?.name];
    if (_provider != null && nextProvider == null) {
      await next.close();
      throw StateError('provider "${_provider!.name}" is gone; the old extensions stay');
    }
    await Future.wait(List.of(_stops));
    await _fireShutdown('reload');
    final old = _loaded;
    _loaded = next..core = this;
    _provider = nextProvider;
    await old.close();
    // What the old extensions showed goes; `session_start` shows the new.
    _lists.clear();
    for (final id in _status.keys.toList()) {
      _setStatus(id, null);
    }
    for (final id in _widgets.keys.toList()) {
      _setWidget(id, null);
    }
    _style.clear();
    _out.add({'type': 'style', 'style': <String, Object?>{}});
    _out.add({'type': 'keys', 'keys': registry.keyInfo});
    await _fireSessionStart(resumed: true);
    return ['Reloaded ${next.registry.count} extensions.', ...next.warnings].join('\n');
  }

  List<Extension> get _extensions => findExtensions(
    options.dataDir,
    Settings.read(options.dataDir),
    disabled: options.disabled,
    extraDirs: options.extensionDirs,
  );

  void _sendExtensions() {
    try {
      _out.add({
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
      _error('$e');
    }
  }

  /// Saves which extensions are on, then reloads. When the reload fails, the old choice comes back.
  Future<void> _setExtensions(Map<Object?, Object?> changes) async {
    String? text;
    try {
      final byName = {for (final e in _extensions) e.name: e};
      for (final name in changes.keys) {
        final extension = byName[name];
        if (extension == null) throw StateError('no extension "$name"');
        if (extension.flag != null) throw StateError('${extension.flag} decides on "$name" in this run');
      }
      void save(bool Function(String name) on) => Settings.change(options.dataDir, (settings) {
        for (final name in changes.keys.cast<String>()) {
          settings.turn(name, on: on(name), byDefault: byName[name]!.onByDefault);
        }
      });
      save((name) => changes[name] == true);
      try {
        text = await _reload();
      } catch (_) {
        save((name) => byName[name]!.enabled);
        rethrow;
      }
    } catch (e) {
      _error('/extensions: $e');
    }
    _out.add({'type': 'command_end', 'name': 'extensions', 'text': text});
  }

  /// Every option that `/settings` can change, with the extension that has it.
  Iterable<(String, Option)> get _options sync* {
    for (final option in denOptions) {
      yield ('den', option);
    }
    for (final e in _extensions.where((e) => e.loads)) {
      for (final option in e.source!.manifest.options) {
        yield (e.name, option);
      }
    }
  }

  void _sendSettings() {
    try {
      final settings = Settings.read(options.dataDir);
      _out.add({
        'type': 'settings',
        'settings': [
          for (final (owner, option) in _options)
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
      _error('$e');
    }
  }

  /// Saves [changes], a list of `{extension, key, value}`. Extensions read their options while they
  /// load, so a change of theirs reloads; when that fails, the old values come back.
  Future<void> _setSettings(List<Object?> changes) async {
    String? text;
    try {
      final settings = Settings.read(options.dataDir);
      final next = <(String, Option), Object?>{};
      for (final {'extension': owner, 'key': key, 'value': value} in changes.cast<Map<Object?, Object?>>()) {
        final found = _options.where((o) => o.$1 == owner && o.$2.key == key).firstOrNull;
        if (found == null) throw StateError('no setting "$key" of $owner');
        if (!found.$2.accepts(value)) {
          throw StateError('${found.$2.type == 'secret' ? 'the value' : '"$value"'} does not fit ${found.$2.label}');
        }
        next[found] = value;
      }
      final old = {for (final (owner, option) in next.keys) (owner, option): settings.valueOf(owner, option)};
      void save(Map<(String, Option), Object?> values) => Settings.change(options.dataDir, (settings) {
        for (final MapEntry(key: (owner, option), :value) in values.entries) {
          settings.setOption(owner, option, value);
        }
      });
      save(next);
      if (next.keys.any((o) => o.$1 != 'den')) {
        try {
          text = await _reload();
        } catch (_) {
          save(old);
          rethrow;
        }
      } else {
        _loaded.settings = Settings.read(options.dataDir);
        text = 'Saved the settings.';
      }
    } catch (e) {
      _error('/settings: $e');
    }
    _out.add({'type': 'command_end', 'name': 'settings', 'text': text});
  }

  /// Saves [places], the order and visibility of the widgets.
  void _placeWidgets(Object? places) {
    try {
      final next = widgetPlaces(places);
      Settings.change(options.dataDir, (settings) => settings.widgets = next);
      _loaded.settings.widgets = next;
    } catch (e) {
      _error('/widgets: $e');
    }
    _out.add({'type': 'widget_places', 'places': widgetPlacesJson(_loaded.settings.widgets)});
  }

  /// `/new`: closes the current log and starts a new session in the same
  /// working directory. Sends a new `session` message.
  Future<void> _newSession() async {
    // `stop` work of the old session finishes first, so it cannot reach the new log.
    await Future.wait(List.of(_stops));
    _log.close();
    _log = EventLog.create(options.sessionDir);
    await _startSession(resumed: false);
    _out.add(info);
  }

  /// `/resume <id>`: closes the current log and continues the session [id].
  /// Sends a `session` message with the `transcript` of the old session.
  Future<void> _resume(String id) async {
    if (id.isEmpty) return _fail('/resume: give a session id');
    final next = EventLog.open(options.sessionDir, id);
    await Future.wait(List.of(_stops));
    _log.close();
    _log = next;
    _restoreModel(_lastModel(next), next.warnings);
    await _startSession(resumed: true);
    _out.add(info);
  }

  /// `/fork`: goes on in a new session with a copy of the conversation as it is
  /// now. The old session stays as it is. Its cache still counts for the
  /// provider, because the history is the same.
  Future<void> _fork() async {
    final path = log.path;
    final first = path.where((e) => e['type'] == EntryType.user).firstOrNull?['data'] as Map?;
    if (first == null) return _fail('/fork: the session has no prompt yet');
    await Future.wait(List.of(_stops));
    final title = '${log.name ?? first['label'] ?? first['text']}'.split('\n').first;
    final short = title.length > 60 ? '${title.substring(0, 60).trimRight()}…' : title;
    final next = EventLog.fork(options.sessionDir, path);
    final from = log.sessionId;
    _log.close();
    _log = next;
    // The name tells the two apart in `/resume`.
    log.append(EntryType.name, {'name': short.endsWith('(fork)') ? short : '$short (fork)'});
    await _startSession(resumed: true, forkedFrom: from);
    _out.add(info);
  }

  /// Whether the user typed the prompt in [data]; false for one of an extension, such as a report.
  static bool _isTyped(Map<Object?, Object?> data) => data['from'] == null || '${data['label']}'.startsWith('/');

  /// The first prompt of the session that the user typed, as clients show it. Null before one.
  String? get _firstTyped {
    final prompts = log.entries.where((e) => e['type'] == EntryType.user).map((e) => e['data'] as Map);
    final first = prompts.where(_isTyped).firstOrNull;
    return (first?['label'] ?? first?['text']) as String?;
  }

  /// Sends the `tree` message: what `/tree` can go to, over all branches.
  void _sendTree() {
    final calls = <Object?, Map<Object?, Object?>>{};
    final nodes = <Map<String, Object?>>[];
    // The entry that stands for each entry that is no node: its nearest ancestor that is one.
    final standIn = <Object?, Object?>{};
    for (final entry in log.entries) {
      final data = entry['data'] as Map;
      if (entry['type'] == EntryType.toolCall) calls[data['id']] = data;
      final (String, Object?)? shown = switch (entry['type']) {
        EntryType.user => (_isTyped(data) ? 'prompt' : 'note', data['label'] ?? data['text']),
        EntryType.assistant when '${data['text'] ?? ''}'.trim().isNotEmpty => ('reply', data['text']),
        // A call and its result are one step.
        EntryType.toolResult => ('tool', jsonEncode(calls[data['id']]?['input'])),
        EntryType.compact => ('compact', data['summary']),
        EntryType.branch when data['summary'] != null => ('branch', data['summary']),
        _ => null,
      };
      final parent = standIn[entry['parent']];
      standIn[entry['id']] = shown == null ? parent : entry['id'];
      if (shown == null) continue;
      final text = '${shown.$2}'.trim();
      nodes.add({
        'id': entry['id'],
        'parent': parent,
        'kind': shown.$1,
        'text': text.length > 300 ? text.substring(0, 300) : text,
        if (shown.$1 == 'tool') 'tool': calls[data['id']]?['name'],
      });
    }
    _out.add({'type': 'tree', 'nodes': nodes, 'leaf': standIn[log.leaf]});
  }

  /// Goes to the entry [id]: before a prompt of the user, whose text the client
  /// gets as `draft` to edit it, or after any other entry. The next prompt starts
  /// a new branch there. With [summarize], the model first sums up what is left.
  Future<void> _go(Object? id, {required bool summarize}) async {
    String? text;
    try {
      final entry = log.entries.where((e) => e['id'] == id).firstOrNull;
      if (entry == null) throw StateError('no entry "$id" in this session');
      final data = entry['data'] as Map;
      final again = entry['type'] == EntryType.user && _isTyped(data);
      final target = (again ? entry['parent'] : id) as String?;
      if (target == null) throw StateError('nothing comes before that prompt');
      if (target == log.leaf) {
        text = 'Already at this point.';
      } else {
        await Future.wait(List.of(_stops));
        final kept = {for (final e in pathTo(log.entries, target)) e['id']};
        final left = compactedPath(log.path).where((e) => !kept.contains(e['id'])).toList();
        String? summary;
        if (summarize && messagesOf(left).isNotEmpty) summary = await _summarize(messagesOf(left));
        final model = _lastModel(log);
        log.append(EntryType.branch, {'from': log.leaf, 'summary': ?summary}, parent: target);
        // The model stays; the other branch may have ended on another one.
        if (model != null && '${_lastModel(log)}' != '$_modelData') log.append(EntryType.model, _modelData);
        final payload = {'session_id': log.sessionId, 'history': deriveHistory(log.path)};
        await _fireEach('branch', (extension) => {...payload, 'records': _recordsOf(extension)});
        await _fire('meter', _meter);
        _resumed = true;
        _out.add({...info, if (again) 'draft': data['label'] ?? data['text']});
      }
    } catch (e) {
      _error('/tree: $e');
    }
    _out.add({'type': 'command_end', 'name': 'tree', 'text': text});
  }

  /// The sessions of the working directory, the one used last first, without the
  /// current one: `{id, label, ts}` (ts: the last prompt). The label is the session name, or the
  /// first prompt. A session with neither is left out.
  List<Map<String, Object?>> get sessions {
    final others = EventLog.summaries(
      options.sessionDir,
    ).where((s) => isSameDirectory(s.cwd, options.cwd) && s.label != null && s.id != log.sessionId).toList();
    others.sort((a, b) => (b.used ?? '').compareTo(a.used ?? ''));
    return [
      for (final s in others) {'id': s.id, 'label': s.label, 'ts': s.used},
    ];
  }

  /// Core-to-client messages. Subscribe before sending a prompt.
  Stream<Map<String, Object?>> get messages => _out.stream;

  /// Sends a client message to the core. Commands run one after another; a prompt joins the running turn.
  void send(Map<String, Object?> message) {
    switch (message['type']) {
      case 'prompt':
        _prompt(_Prompt(message['text'] as String));
      case 'command':
        _enqueue(() => _command(message['name'] as String, message['args'] as String? ?? ''));
      case 'key':
        _key(message['key']);
      case 'level':
        final level = message['level'];
        if (!thinkingLevels.contains(level)) {
          return _error('unknown thinking level "$level"; known: ${thinkingLevels.join(', ')}');
        }
        // Queued like `model`: the entry must not land between the entries of a running turn.
        _enqueue(() async {
          _level = level as String;
          await _fire('model', _modelChanged());
        });
      case 'model':
        _enqueue(() => _switch(message['provider'], message['model']));
      case 'sessions':
        _out.add({'type': 'sessions', 'sessions': sessions});
      case 'models':
        _sendModels();
      case 'tree':
        final id = message['go'];
        id == null ? _sendTree() : _enqueue(() => _go(id, summarize: message['summarize'] == true));
      case 'context':
        unawaited(_sendContext());
      case 'extensions':
        final changes = message['set'];
        changes is Map ? _enqueue(() => _setExtensions(changes)) : _sendExtensions();
      case 'settings':
        final changes = message['set'];
        changes is List ? _enqueue(() => _setSettings(changes)) : _sendSettings();
      case 'widgets':
        _placeWidgets(message['set']);
      case 'commands':
        final names = [...coreCommands.keys, ...registry.commands.keys]..sort();
        _out.add({
          'type': 'commands',
          'commands': [
            for (final name in names)
              {
                'name': name,
                'description': ?(coreCommands[name] ?? registry.commandDescriptions[name]),
                if (registry.inlineCommands.contains(name)) 'inline': true,
              },
          ],
        });
      case 'cancel':
        if (_procs.turn == null) return;
        _cancelled = true;
        _procs.cancel();
        _http.cancel();
      default:
        _error('unknown client message ${message['type']}');
    }
  }

  /// Runs the handler of [key] at once, also during a turn: the user is typing.
  Future<void> _key(Object? key) async {
    final handler = registry.keys[key];
    if (handler == null) return _error('no extension has the key $key');
    try {
      await handler.call(const []);
    } on LuaError catch (e) {
      if (_closing == null) _error('$key: $e');
    }
  }

  /// Runs [work] after everything sent before it. A prompt sent later waits for it too.
  void _enqueue(Future<void> Function() work) {
    _pending++;
    _queue = _queue.then((_) {
      _pending--;
      return work();
    });
  }

  /// Runs [prompt] as a turn, or lets the running turn take it (see [_steer]).
  /// Behind a queued command it only waits: `/new` and then a prompt means the new session.
  void _prompt(_Prompt prompt) {
    if (_pending > 0) return _enqueue(() => _start(prompt));
    _waiting.add(prompt);
    _queue = _queue.then((_) async {
      if (prompt.taken) return;
      _waiting.remove(prompt);
      await _start(prompt);
    });
  }

  /// Runs the turn of [prompt]. Drops a prompt that an extension sent to an
  /// earlier session, or that comes at exit, when nobody would see the turn. After [terminate], drops any.
  Future<void> _start(_Prompt prompt) async {
    if (_terminated || prompt.from != null && (_closing != null || prompt.session != log.sessionId)) return;
    if (_provider == null) {
      // The prompt stays out of the log: no model ever saw it.
      _error(_noProvider);
      return _out.add({'type': 'turn_end', 'text': null});
    }
    await Processes.insideTurn(() => _turn(prompt));
  }

  /// Adds the prompts that came in during the turn to the history. Runs only
  /// after the tool calls of a reply, where a provider accepts a user message.
  Future<void> _steer() async {
    while (_waiting.isNotEmpty) {
      final prompt = await _rewritten(_waiting.removeAt(0)..taken = true);
      _logPrompt(prompt, steered: true);
      await _fire('steer', {'prompt': prompt.text});
    }
  }

  /// [prompt] after the `prompt` handlers. Clients go on showing what was sent.
  Future<_Prompt> _rewritten(_Prompt prompt) async {
    var text = prompt.text;
    final notes = [...prompt.notes];
    String? receiver;
    for (final handler in registry.handlers['prompt'] ?? const <Handler>[]) {
      try {
        final answer = await handler.call([
          {'text': text},
        ]);
        if (answer is String) text = answer;
        if (answer is Map && answer['text'] is String) {
          text = answer['text'] as String;
          if (answer['note'] case final String note) notes.add(note);
          if (answer['received'] == true) receiver = handler.extension.name;
        }
      } on LuaError catch (e) {
        _error('${handler.extension.name}: prompt handler failed: $e');
      }
    }
    if (text == prompt.text) return prompt;
    return _Prompt(
      text,
      label: prompt.label ?? prompt.text,
      from: receiver ?? prompt.from,
      notes: notes,
      request: prompt.request,
      received: receiver != null,
    );
  }

  void _logPrompt(_Prompt prompt, {required bool steered}) {
    final data = {
      'text': prompt.text,
      'label': ?prompt.label,
      'from': ?prompt.from,
      if (prompt.notes.isNotEmpty) 'notes': prompt.notes,
      'request': ?prompt.request,
    };
    log.append(EntryType.user, data);
    _out.add({'type': 'prompt', ...data, 'steered': steered, if (prompt.received) 'received': true});
  }

  /// Sends the `models` message: the models of every provider, in load order.
  /// A provider whose list fails shows at its default, after an `error`.
  Future<void> _sendModels() async {
    final models = <Map<String, Object?>>[];
    for (final p in registry.providers.values) {
      try {
        models.addAll(
          await _listOf(p) ??
              [
                {'provider': p.name, 'model': null},
              ],
        );
      } on LuaError catch (e) {
        _error('provider ${p.name}: cannot list its models: $e');
        models.add({'provider': p.name, 'model': null});
      }
    }
    _out.add({'type': 'models', 'models': models});
  }

  /// The models of [p] as `{provider, model, name, context_window}`, asked
  /// once and kept. Null when [p] has no list. Throws [LuaError].
  Future<List<Map<String, Object?>>?> _listOf(Provider p) async {
    final handler = p.models;
    if (handler == null) return null;
    if (_lists[p.name] case final list?) return list;
    final answer = await handler.call(const []);
    if (answer is! List) throw LuaError('models must return a list');
    return _lists[p.name] = [
      for (final m in answer)
        if (m is Map && m['id'] is String)
          {
            'provider': p.name,
            'model': m['id'],
            if (m['name'] is String) 'name': m['name'],
            if (m['context_window'] case final int w when w > 0) 'context_window': w,
          },
    ];
  }

  /// Switches to [name] and [model] (null: its default) from the next turn.
  /// The meter takes the window of the new model, from the model list if it
  /// has one; the next turn compacts first when the history no longer fits.
  Future<void> _switch(Object? name, Object? model) async {
    final next = registry.providers[name];
    if (next == null) return _error('unknown provider "$name"; known: ${registry.providers.keys.join(', ')}');
    if (model is! String?) return _error('model must be a string');
    _provider = next;
    _model = model;
    _window = null;
    try {
      final listed = (await _listOf(next))?.where((m) => m['model'] == model).firstOrNull;
      _window = listed?['context_window'] as int?;
    } on LuaError {
      // No list: the provider's registered window stands until its first reply.
    }
    await _fire('model', _modelChanged());
    await _sendMeter();
  }

  /// Records the provider, model and level in a `model` entry and tells the
  /// client. Returns the payload for the `model` hooks.
  Map<String, Object?> _modelChanged() {
    final data = _modelData;
    log.append(EntryType.model, data);
    _out.add({'type': 'model', ...data});
    return data;
  }

  /// Info a client shows at start.
  Map<String, Object?> get info => {
    'type': 'session',
    'id': log.sessionId,
    'log': log.file.path,
    'provider': _provider?.name,
    'model': _model,
    'level': _level,
    'levels': thinkingLevels,
    'name': log.name,
    'cwd': options.cwd,
    'branch': gitBranch(options.cwd),
    'status': Map.of(_status),
    'status_positions': Map.of(_statusPositions),
    'status_colors': Map.of(_statusColors),
    'style': Map.of(_style),
    'widgets': Map.of(_widgets),
    'widget_places': widgetPlacesJson(_loaded.settings.widgets),
    'keys': registry.keyInfo,
    'meter': _meter,
    if (_resumed) 'transcript': log.path.where((e) => e['type'] != EntryType.record).toList(),
    'warnings': log.warnings,
  };

  /// Closes the core once; a later call waits for the first. `shutdown`
  /// handlers get [reason]: `quit`, or `signal` when the system ends den.
  Future<void> close({String reason = 'quit'}) => _closing ??= _close(reason);
  Future<void>? _closing;

  /// Closes the core because the system ends den: cancels the running turn, drops the prompts that
  /// wait, and gives up on slow work after [limit]. Also hurries a [close] that already waits.
  Future<void> terminate({Duration limit = terminateTimeout}) async {
    if (_terminated) return close();
    _terminated = true;
    send({'type': 'cancel'});
    final timer = Timer(limit, _giveUp.complete);
    await close(reason: 'signal');
    timer.cancel();
  }

  var _terminated = false;
  final _giveUp = Completer<void>();

  Future<void> _close(String reason) async {
    var finished = false;
    Future<void> finish() async {
      await _queue;
      await Future.wait(List.of(_stops));
      finished = true;
    }

    await Future.any([finish(), _giveUp.future]);
    await _fireShutdown(reason);
    await _loaded.close();
    // Work that den gave up on may still write; the exit of the process ends it.
    if (!finished) return;
    log.close();
    await _out.close();
  }

  /// `shutdown` handlers get a short time; a hung one must not keep den open.
  Future<void> _fireShutdown(String reason) =>
      _fire('shutdown', {'reason': reason}).timeout(shutdownTimeout, onTimeout: () => const []);

  Future<void> _turn(_Prompt sent) async {
    _procs.turn = {};
    _http.turn = {};
    try {
      final prompt = await _rewritten(sent);
      _logPrompt(prompt, steered: false);
      final context = _contributions = await _contribute(prompt.text);
      var text = '';
      while (true) {
        if (!_cancelled) await _autoCompact();
        if (_cancelled) break;
        final reply = await _ask([systemPrompt, for (final c in context) c.text].join('\n\n'), deriveHistory(log.path));
        text = reply.text;
        if (_cancelled) {
          // The user saw this text, so the model gets it too. A provider refuses a message without text.
          if (text.trim().isNotEmpty) {
            log.append(EntryType.assistant, {'text': text, 'stop_reason': 'cancelled', 'usage': reply.usage});
          }
          break;
        }
        log.append(EntryType.assistant, {
          'text': reply.text,
          if (reply.thinking.isNotEmpty) 'thinking': reply.thinking,
          'stop_reason': reply.stopReason,
          'usage': reply.usage,
        });
        await _pin(reply.model);
        await _sendMeter();
        if (reply.toolCalls.isEmpty) break;
        for (final call in reply.toolCalls) {
          if (_cancelled) break;
          await _runTool(call);
        }
        if (_cancelled) break;
        await _steer();
      }
      if (_cancelled) _error('cancelled');
      _out.add({'type': 'turn_end', 'text': text});
      _stop({'text': text});
    } catch (e) {
      _error('$e');
      _out.add({'type': 'turn_end', 'text': null});
      _stop({'text': null, 'error': '$e'});
    } finally {
      _cancelled = false;
      _procs.turn = null;
      _http.turn = null;
    }
  }

  /// What the `before_turn` handlers add to the system prompt, in load order.
  /// With [preview], only those run that change nothing.
  Future<List<_Contribution>> _contribute(String prompt, {bool preview = false}) async {
    final added = <_Contribution>[];
    for (final handler in registry.handlers['before_turn'] ?? const <Handler>[]) {
      if (preview && !registry.previews.contains(handler)) continue;
      if (_cancelled && !preview) break;
      try {
        final answer = await handler.call([
          {'prompt': prompt, 'name': log.name, 'first_prompt': _firstTyped},
        ]);
        if (answer is String) added.add((extension: handler.extension.name, text: answer));
      } on LuaError catch (e) {
        _error('${handler.extension.name}: before_turn handler failed: $e');
      }
    }
    return added;
  }

  /// What the running or the last turn added to the system prompt. Null before the first turn of a
  /// session, and after a change of the extensions.
  List<_Contribution>? _contributions;

  /// Sends the `context` message: all that the model gets, in parts.
  Future<void> _sendContext() async {
    final sent = _contributions;
    final system = sent ?? await _contribute('', preview: true);
    final parts = <Map<String, Object?>>[];
    void add(String title, String text, {int? tokens}) {
      if (text.isNotEmpty) parts.add({'title': title, 'text': text, 'tokens': tokens ?? estimateText(text)});
    }

    add('system · den', systemPrompt);
    for (final part in system) {
      add('system · ${part.extension}', part.text);
    }
    final tools = <String, List<Tool>>{};
    for (final tool in registry.tools.values.where((t) => _offers(t.name))) {
      tools.putIfAbsent(tool.run.extension.name, () => []).add(tool);
    }
    const json = JsonEncoder.withIndent('  ');
    for (final MapEntry(key: extension, value: list) in tools.entries) {
      add(
        'tools · $extension (${list.length})',
        [for (final t in list) '${t.name}\n${t.description}\n${json.convert(t.parameters)}'].join('\n\n'),
        tokens: list.fold<int>(0, (sum, t) => sum + estimateText(jsonEncode(t.schema))),
      );
    }

    // The conversation by kind, each in order, as derived for the next call.
    final path = compactedPath(log.path);
    void addEntries(String title, Set<String> types, String Function(Map<Object?, Object?> data) text) {
      final entries = path.where((e) => types.contains(e['type'])).toList();
      add(
        '$title (${entries.length})',
        [for (final e in entries) text(e['data'] as Map)].where((t) => t.isNotEmpty).join('\n\n───\n\n'),
        tokens: entries.fold<int>(0, (sum, e) => sum + estimateTokens(e)),
      );
    }

    addEntries('summary of what came before', {EntryType.compact}, (d) => '${d['summary']}');
    addEntries('summary of other branches', {EntryType.branch}, (d) => '${d['summary'] ?? ''}');
    addEntries('prompts', {EntryType.user}, (d) => '${d['text']}');
    addEntries('replies', {EntryType.assistant}, (d) => '${d['text']}');
    addEntries('tool calls', {EntryType.toolCall}, (d) => '${d['name']} ${json.convert(d['input'])}');
    addEntries('tool results', {EntryType.toolResult}, (d) {
      final images = d['images'];
      return '${d['content']}${images is List ? '\n[${images.length} images]' : ''}';
    });
    _out.add({'type': 'context', 'parts': parts, 'sent': sent != null, 'meter': _meter});
  }

  /// Fires `stop` after a turn, a failed one too. Slow `stop` work (memory retain) must not hold
  /// the prompt back, so the turn does not wait for it; [close] does.
  void _stop(Map<String, Object?> payload) {
    final stop = Processes.outsideTurn(
      () => _fire('stop', payload),
    ).then<void>((_) {}, onError: (Object e) => _error('$e'));
    _stops.add(stop);
    stop.whenComplete(() => _stops.remove(stop));
  }

  /// With no model set, takes [answered], the model that answered, as the
  /// model of the session, so the bar names it and the next start uses it.
  Future<void> _pin(String? answered) async {
    if (_model != null || answered == null) return;
    _model = answered;
    await _fire('model', _modelChanged());
  }

  Future<void> _command(String name, String args) async {
    String? text;
    _prompted = _failed = false;
    try {
      if (name == 'compact') {
        if (!await _compact()) _fail('/compact: nothing to compact');
      } else if (name == 'new') {
        await _newSession();
      } else if (name == 'resume') {
        await _resume(args.trim());
      } else if (name == 'fork') {
        await _fork();
      } else if (name == 'name') {
        _name(args.trim());
      } else if (name == 'reload') {
        text = await _reload();
      } else {
        final handler = registry.commands[name];
        if (handler == null) {
          _fail('unknown command /$name');
        } else {
          final result = await handler.call([args]);
          if (result is String) text = result;
        }
      }
    } catch (e) {
      _fail('/$name: $e');
    }
    _out.add({
      'type': 'command_end',
      'name': name,
      'text': text,
      if (_prompted) 'prompted': true,
      if (_failed) 'failed': true,
    });
  }

  /// Names the session: appends a `name` entry and tells clients.
  void _name(String text) {
    if (text.isEmpty) return _fail('/name: give a name, as in /name fix the footer');
    _setName(text);
  }

  void _setName(String name) {
    log.append(EntryType.name, {'name': name});
    _out.add({'type': 'name', 'name': name});
  }

  /// Compacts when the meter reaches the option `compact_at` (percent) of the context window.
  /// A failed compaction is reported; the turn goes on.
  Future<void> _autoCompact() async {
    final m = meter(log.path, _contextWindow);
    if (m['used']! < (_option('compact_at') as int) / 100 * m['limit']!) return;
    try {
      await _compact();
    } catch (e) {
      if (!_cancelled) _error('compaction failed: $e');
    }
  }

  /// The value of the core option [key].
  Object? _option(String key) => _loaded.option(key);

  /// A summary of [messages] from the provider.
  Future<String> _summarize(List<Message> messages) async {
    final request = [
      ...messages,
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': compactPrompt},
        ],
      },
    ];
    final reply = await _ask(systemPrompt, request, purpose: 'compact');
    // Half a summary must not replace the conversation.
    if (_cancelled) throw StateError('cancelled');
    return reply.text;
  }

  /// Replaces everything before the last user prompt with a summary from the
  /// provider, changed by the `compact` hook. Appends one `compact` entry.
  /// Returns false when no prompt came before the last one since the last compaction.
  Future<bool> _compact() async {
    final path = compactedPath(log.path);
    final kept = path.lastIndexWhere((e) => e['type'] == EntryType.user);
    final range = path.sublist(0, kept < 0 ? path.length : kept);
    // Without a prompt, the range holds at most an earlier summary.
    if (!range.any((e) => e['type'] == EntryType.user)) return false;
    final messages = messagesOf(range);
    final before = meter(log.path, _contextWindow);
    var summary = await _summarize(messages);
    final (from, to) = (range.first['id'], range.last['id']);
    final changed = await _fire('compact', {'summary': summary, 'messages': messages, 'from': from, 'to': to});
    summary = changed.whereType<String>().lastOrNull ?? summary;
    final data = {'from': from, 'to': to, 'summary': summary};
    log.append(EntryType.compact, data);
    final after = meter(log.path, _contextWindow);
    int count(String type) => range.where((e) => e['type'] == type).length;
    _out.add({
      'type': 'compact',
      ...data,
      'before': before['used'],
      'after': after['used'],
      'prompts': count(EntryType.user),
      'tool_calls': count(EntryType.toolCall),
    });
    await _sendMeter();
    return true;
  }

  /// Asks the provider. A turn ([purpose] `turn`) sends the tools and streams
  /// text deltas to the client; a summary request ([purpose] `compact`) does neither.
  /// After a cancel, returns what arrived: the error is only that of the killed provider.
  Future<_Reply> _ask(String system, List<Message> messages, {String purpose = 'turn'}) async {
    final provider = _provider ?? (throw StateError(_noProvider));
    final stream = purpose == 'turn';
    final reply = _Reply();
    _emit = (event) {
      switch (event['type']) {
        case 'text':
          final delta = event['text'] as String? ?? '';
          reply.text += delta;
          if (stream) _out.add({'type': 'text_delta', 'text': delta});
        case 'thinking':
          // Hidden thinking arrives as empty deltas: there is nothing to show.
          final delta = event['text'] as String? ?? '';
          if (delta.isEmpty) return;
          reply.thinking += delta;
          if (stream) _out.add({'type': 'thinking_delta', 'text': delta});
        case 'tool_call':
          reply.toolCalls.add({
            'id': event['id'] ?? 'call_${reply.toolCalls.length + 1}',
            'name': event['name'],
            'input': event['input'] ?? <String, Object?>{},
          });
        case 'usage':
          // A provider that learns the context window from the model reports it here.
          final window = event['context_window'];
          if (window is num && window > 0) _window = window.toInt();
          if (event['model'] case final String model when model.isNotEmpty) reply.model = model;
          reply.usage = {...event}
            ..remove('type')
            ..remove('context_window')
            ..remove('model');
        case 'stop':
          reply.stopReason = event['reason'] as String?;
        default:
          throw HostError('emit: unknown event type ${event['type']}');
      }
    };
    try {
      await provider.stream.call([
        {
          'system': system,
          'messages': messages,
          'tools': stream
              ? [for (final t in registry.tools.values.where((t) => _offers(t.name))) t.schema]
              : const <Object?>[],
          'purpose': purpose,
          'model': ?_model,
          'level': _level,
        },
      ]);
    } on LuaError catch (e) {
      if (!_cancelled) throw LuaError('provider ${provider.name}: $e');
    } finally {
      _emit = null;
    }
    return reply;
  }

  bool _offers(Object? tool) => options.tools?.contains(tool) ?? true;

  Future<void> _runTool(Map<String, Object?> call) async {
    log.append(EntryType.toolCall, call);
    _out.add({'type': 'tool_call', ...call});
    // A tool_call handler returning {block = reason} stops the call; the first block wins.
    String? blocked;
    for (final answer in await _fire('tool_call', call)) {
      if (blocked == null && answer is Map && answer['block'] != null && answer['block'] != false) {
        blocked = '${answer['block']}';
      }
    }
    final tool = _offers(call['name']) ? registry.tools[call['name']] : null;
    Map<String, Object?> result;
    if (blocked != null) {
      result = {'content': 'blocked: $blocked', 'is_error': true};
    } else if (tool == null) {
      result = {'content': 'unknown tool "${call['name']}"', 'is_error': true};
    } else {
      try {
        result = _toolResult(await tool.run.call([call['input'], call['id']]));
      } on LuaError catch (e) {
        result = {'content': e.message, 'is_error': true};
      }
    }
    result = {'id': call['id'], ...result};
    // A tool_result handler returning a table replaces the result; later handlers see the change.
    for (final handler in registry.handlers['tool_result'] ?? const <Handler>[]) {
      try {
        final answer = await handler.call([
          {...result, 'name': call['name']},
        ]);
        // A handler that names no images leaves those of the tool.
        if (answer is Map) result = {'id': call['id'], 'images': ?result['images'], ..._toolResult(answer)};
      } on LuaError catch (e) {
        _error('${handler.extension.name}: tool_result handler failed: $e');
      }
    }
    log.append(EntryType.toolResult, result);
    _out.add({'type': 'tool_result', ...result});
  }

  Map<String, Object?> _toolResult(Object? value) => switch (value) {
    String text => {'content': text, 'is_error': false},
    Map map => {
      'content': '${map['content'] ?? ''}',
      'is_error': map['is_error'] == true,
      if (imageReferences(map['images']) case final images when images.isNotEmpty) 'images': images,
    },
    _ => {'content': '${value ?? ''}', 'is_error': false},
  };

  /// Runs the handlers of [event] in load order and returns their results.
  /// A failing handler becomes an error message; the others still run.
  Future<List<Object?>> _fire(String event, Map<String, Object?> payload) => _fireEach(event, (_) => payload);

  /// [_fire] with a payload for each extension.
  Future<List<Object?>> _fireEach(String event, Map<String, Object?> Function(String) payload) async {
    final results = <Object?>[];
    for (final handler in registry.handlers[event] ?? const <Handler>[]) {
      final extension = handler.extension.name;
      try {
        results.add(await handler.call([payload(extension)]));
      } on LuaError catch (e) {
        _error('${handler.extension.name}: $event handler failed: $e');
      }
    }
    return results;
  }

  /// Runs a `den.task` function on its own. Its extension can close first, at `/reload` or at exit.
  Future<void> _task(Handler task, Registry owner) async {
    try {
      await task.call(const []);
    } on LuaError catch (e) {
      if (owner == registry && _closing == null) _error('${task.extension.name}: task failed: $e');
    }
  }

  /// Reports why the running command failed.
  void _fail(String message) {
    _failed = true;
    _error(message);
  }

  void _error(String message) {
    log.append(EntryType.error, {'message': message});
    _out.add({'type': 'error', 'message': message});
  }

  /// Sets the status item [id], or removes it when [text] is null.
  void _setStatus(String id, String? text, {String position = 'left', String? color}) {
    if (text == null) {
      _status.remove(id);
      _statusPositions.remove(id);
      _statusColors.remove(id);
    } else {
      _status[id] = text;
      _statusPositions[id] = position;
      color == null ? _statusColors.remove(id) : _statusColors[id] = color;
    }
    _out.add({'type': 'status', 'id': id, 'text': text, if (text != null) 'position': position, 'color': ?color});
  }

  /// Shows [widget] under [id], or removes it when null.
  void _setWidget(String id, Map<String, Object?>? widget) {
    widget == null ? _widgets.remove(id) : _widgets[id] = widget;
    _out.add({'type': 'widget', 'id': id, 'widget': widget});
  }

  Future<Object?> _serveHost(LuaExtension ext, String op, Map<String, Object?> args, Registry registry) async {
    switch (op) {
      case 'emit':
        final emit = _emit;
        if (emit == null) throw HostError('emit: no provider call is running');
        emit(args);
        return null;
      case 'task':
        unawaited(_task(Handler(ext, args['handler'] as int), registry));
        return null;
      case 'prompt':
        final (text, label) = (args['text'], args['label']);
        if (text is! String || text.trim().isEmpty) throw HostError('den.prompt: text must be a string with content');
        if (label is! String?) throw HostError('den.prompt: label must be a string');
        final (note, request) = (args['note'], args['request']);
        if (note is! String? || request is! String?) throw HostError('den.prompt: note and request must be strings');
        // An extension that /reload replaced has no say any more.
        if (registry != this.registry) return null;
        _prompted = true;
        _prompt(_Prompt(text, label: label, from: ext.name, session: log.sessionId, notes: [?note], request: request));
        return null;
      case 'record':
        final data = args['data'];
        if (data is! Map) throw HostError('den.record: data must be a table with names');
        // An extension that /reload replaced has no say any more.
        if (registry == this.registry) log.append(EntryType.record, {'extension': ext.name, 'data': data});
        return null;
      case 'name':
        final text = args['text'];
        // The name goes to the terminal: no control or text direction characters.
        final name = text is String
            ? text.replaceAll(RegExp(r'[\s\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]+'), ' ').trim()
            : '';
        if (name.isEmpty) throw HostError('den.name: text must be a string with content');
        // The text can be for a session that `/new` replaced meanwhile.
        if (args['session'] case final id? when id != log.sessionId) return false;
        // A name that is there can be the one of the user. A replaced extension has no say any more.
        if (log.name != null || registry != this.registry) return false;
        _setName(name);
        return true;
      case 'sleep':
        final ms = args['ms'];
        if (ms is! num) throw HostError('den.sleep: ms must be a number');
        await Future<void>.delayed(Duration(milliseconds: ms.toInt()));
        return null;
      case 'cancelled':
        return _cancelled;
      case 'tool.output':
        var text = '${args['text'] ?? ''}';
        // A tool_output handler returning a string replaces the text. Handlers of the tool's own
        // extension are skipped: its Lua state is busy running the tool.
        for (final handler in registry.handlers['tool_output'] ?? const <Handler>[]) {
          if (handler.extension == ext) continue;
          try {
            final answer = await handler.call([
              {'id': args['id'], 'text': text},
            ]);
            if (answer is String) text = answer;
          } on LuaError catch (e) {
            _error('${handler.extension.name}: tool_output handler failed: $e');
          }
        }
        if (text.isNotEmpty) _out.add({'type': 'tool_output', 'id': args['id'], 'text': text});
        return null;
      case 'ui.status':
        final (id, text) = (args['id'], args['text']);
        if (id is! String) throw HostError('den.ui.status: id must be a string');
        if (text is! String?) throw HostError('den.ui.status: text must be a string or nil');
        final position = args['position'] ?? 'left';
        if (position is! String || !statusPositions.contains(position)) {
          throw HostError('den.ui.status: position must be left, right or bar');
        }
        final color = args['color'];
        if (color != null && (color is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color))) {
          throw HostError('den.ui.status: color must be a #rrggbb color');
        }
        _setStatus(id, text, position: position, color: color as String?);
        return null;
      case 'ui.widget':
        final (id, widget) = (args['id'], args['widget']);
        if (id is! String || id.isEmpty) throw HostError('den.ui.widget: id must be a string');
        final checked = widget == null ? null : checkWidget(widget);
        // An extension that /reload replaced has no say any more.
        if (registry == this.registry) _setWidget('${ext.name}/$id', checked);
        return null;
      case 'ui.insert':
        final text = args['text'];
        if (text is! String) throw HostError('den.ui.insert: text must be a string');
        _out.add({'type': 'insert', 'text': text});
        return null;
      case 'ui.style':
        _style.addAll(_checkStyle(args['style']));
        _out.add({'type': 'style', 'style': Map.of(_style)});
        return null;
      default:
        throw HostError('unknown host function $op');
    }
  }
}

/// One loaded set of extensions, with the processes and the HTTP streams they
/// started. `/reload` replaces the whole set.
class _Loaded {
  final registry = Registry();
  final ImageStore images;
  final HttpStreams http;
  final Processes procs;

  /// The enabled extensions that did not load, and why.
  final warnings = <String>[];

  /// The core the extensions talk to. Null while they load.
  Core? core;

  /// The settings as they were when this set loaded, or when the user last saved a core option.
  Settings settings;

  /// The directory of each extension that wrote a temp file. [close] deletes them.
  final _temps = <LuaExtension, Directory>{};

  _Loaded._(this.procs, this.images, this.settings) : http = HttpStreams(images);

  /// The value of the core option [key].
  Object? option(String key) => settings.valueOf('den', denOptions.firstWhere((o) => o.key == key));

  /// Loads the extensions of [findExtensions] that are on. With [skipBroken], one of
  /// the user that fails gives a warning; a bundled one that fails always throws.
  static Future<_Loaded> load(CoreOptions options, {required bool skipBroken}) async {
    final dotenv = readDotEnv(options.dataDir, options.env);
    final settings = Settings.read(options.dataDir);
    final loaded = _Loaded._(Processes(options.env, dotenv), ImageStore(options.dataDir), settings);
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
        if (!extension.loads) continue;
        final src = extension.source!;
        LuaExtension? partial;
        try {
          final ext = await LuaExtension.load(src.manifest.name, src.source, (e, op, args) {
            partial = e;
            if (op == 'register') return Future.sync(() => loaded.registry.register(e, args));
            if (op == 'unregister') return Future.sync(() => loaded.registry.unregister(e, args));
            if (op == 'setting') return Future.sync(() => _setting(src.manifest, settings, args['key']));
            if (!_granted(src.manifest, op)) return _denied(e, op);
            if (op == 'secrets') return Future.value(settings.secrets);
            final confined = _isConfined(src.manifest, confineFiles: loaded.option('confine_files') == true);
            return loaded._serve(options, dotenv, e, op, confined ? _confine(op, args, options.cwd) : args);
          });
          loaded.registry.track(ext);
        } catch (e) {
          if (extension.origin == 'bundled') rethrow;
          if (!skipBroken) throw StateError('extension "${extension.name}": $e');
          loaded.warnings.add('extension "${extension.name}" is not loaded: $e');
          if (partial case final ext?) {
            loaded.registry.drop(ext);
            await loaded.procs.killOf(ext);
            await loaded.http.closeAll(ext);
          }
        }
      }
    } catch (_) {
      await loaded.close();
      rethrow;
    }
    return loaded;
  }

  static Object? _setting(Manifest manifest, Settings settings, Object? key) {
    final option = manifest.options.where((o) => o.key == key).firstOrNull;
    if (option == null) throw HostError('den.setting: extension.json has no setting "$key"');
    return settings.valueOf(manifest.name, option);
  }

  /// Serves a host function. Those that need the [core] fail while the extensions load.
  Future<Object?> _serve(
    CoreOptions options,
    Map<String, String> dotenv,
    LuaExtension ext,
    String op,
    Map<String, Object?> args,
  ) async => switch (op) {
    'platform' => Platform.operatingSystem,
    'executable' => Platform.resolvedExecutable,
    'cwd' => options.cwd,
    'now' => DateTime.now().millisecondsSinceEpoch,
    'date' => DateTime.now().toIso8601String().substring(0, 10),
    _ when op.startsWith('proc.') => procs.serve(ext, op, args, options.cwd),
    _ when op.startsWith('http.') => http.serve(ext, op, args),
    'env' when args['name'] == null => {...dotenv, ...options.env},
    'env' => options.env[args['name']] ?? dotenv[args['name']],
    'fs.image' => switch (args['path']) {
      final String path => images.add(resolvePath(path, options.cwd)),
      _ => throw HostError('den.fs.image: path must be a string'),
    },
    'fs.temp' => _writeTemp(options, ext, args),
    'fs.read' || 'fs.write' || 'fs.list' || 'http' => _serveOptions(options, op, args),
    _ => (core ?? (throw HostError('$op does not work while an extension loads')))._serveHost(ext, op, args, registry),
  };

  /// Writes a temp file of [ext] and returns its path. Its directory is private before the file is in it, so
  /// no other user ever reaches the file, not even after a crash.
  Future<String> _writeTemp(CoreOptions options, LuaExtension ext, Map<String, Object?> args) async {
    final (name, content) = (args['name'], args['content']);
    if (name is! String || !RegExp(r'^\w[\w.-]*$').hasMatch(name)) {
      throw HostError('den.fs.temp: name must be a file name of letters, digits, ".", "_" and "-"');
    }
    if (content is! String) throw HostError('den.fs.temp: content must be a string');
    try {
      var dir = _temps[ext];
      // The system may have cleaned up its temp directory since the last call.
      if (dir == null || !dir.existsSync()) {
        final parent = Directory(options.env['TMPDIR'] ?? Directory.systemTemp.path);
        dir = parent.createTempSync('den-');
        _makePrivate(dir);
        _temps[ext] = dir;
      }
      final file = File('${dir.path}${Platform.pathSeparator}$name');
      await file.writeAsString(content, flush: true);
      return file.path;
    } on FileSystemException catch (e) {
      throw HostError('den.fs.temp: ${e.message}: ${e.path}${e.osError == null ? '' : ' (${e.osError!.message})'}');
    }
  }

  /// Lets only the user enter [dir]. createTemp makes it 0700 on macOS, but 0755 on Linux. The temp directory of
  /// Windows belongs to the user.
  static void _makePrivate(Directory dir) {
    if (Platform.isWindows) return;
    try {
      if (Process.runSync('chmod', ['700', dir.path]).exitCode == 0) return;
    } on ProcessException {
      // No chmod on PATH.
    }
    dir.deleteSync();
    throw HostError('den.fs.temp: cannot make ${dir.path} private');
  }

  /// Kills the processes, deletes the temp files they used, closes the streams and closes the Lua states.
  Future<void> close() async {
    await procs.kill();
    for (final dir in _temps.values) {
      // A file that something still holds (Windows) must not stop the exit.
      await dir.delete(recursive: true).then<void>((_) {}, onError: (_) {});
    }
    await http.closeAll();
    registry.close();
  }
}

/// Text that [extension] adds to the system prompt.
typedef _Contribution = ({String extension, String text});

/// A prompt of a client, or of the extension [from]. Clients show [label], if any, in place of [text].
class _Prompt {
  final String text;
  final String? label;
  final String? from;

  /// What extensions added to the text, such as `skill grilling`.
  final List<String> notes;

  /// The part of an extension's prompt that the user typed, if any.
  final String? request;

  /// Whether a client sent it, but [from] knows it as a message from elsewhere, not of the user.
  final bool received;

  /// The session that was open when [from] sent it.
  final String? session;

  /// A running turn took it, so it starts no turn of its own.
  var taken = false;

  _Prompt(this.text, {this.label, this.from, this.session, this.notes = const [], this.request, this.received = false});
}

class _Reply {
  String text = '';
  String thinking = '';
  final toolCalls = <Map<String, Object?>>[];
  Map<String, Object?>? usage;
  String? stopReason;

  /// The model that answered, from the `usage` event, if the provider names it.
  String? model;
}

/// Host functions that need only [options], so they also serve extensions
/// while they load: `fs.read`, `fs.write`, `fs.list` and `http`.
Future<Object?> _serveOptions(CoreOptions options, String op, Map<String, Object?> args) async => switch (op) {
  'http' => await httpRequest(args),
  _ => await _serveFs(options.cwd, op, args),
};

Future<Object?> _serveFs(String cwd, String op, Map<String, Object?> args) async {
  String resolve(String path) => resolvePath(path, cwd);
  switch (op) {
    case 'fs.read':
      final path = args['path'];
      if (path is! String) throw HostError('den.fs.read: path must be a string');
      final file = File(resolve(path));
      try {
        return await file.readAsString();
      } on FileSystemException catch (e) {
        throw HostError('den.fs.read: ${e.message}: $path${e.osError == null ? '' : ' (${e.osError!.message})'}');
      }
    case 'fs.list':
      final path = args['path'];
      if (path is! String) throw HostError('den.fs.list: path must be a string');
      try {
        final names = {
          await for (final e in Directory(resolve(path)).list())
            e.path.substring(e.parent.path.length).replaceFirst(RegExp(r'^[/\\]'), ''):
                // A link counts as what it points to.
                await FileSystemEntity.isDirectory(e.path) ? 'dir' : 'file',
        };
        return [
          for (final name in names.keys.toList()..sort()) {'name': name, 'type': names[name]},
        ];
      } on FileSystemException catch (e) {
        throw HostError('den.fs.list: ${e.message}: $path${e.osError == null ? '' : ' (${e.osError!.message})'}');
      }
    case 'fs.write':
      final path = args['path'];
      final content = args['content'];
      if (path is! String) throw HostError('den.fs.write: path must be a string');
      if (content is! String) throw HostError('den.fs.write: content must be a string');
      final file = File(resolve(path));
      try {
        await file.parent.create(recursive: true);
        await file.writeAsString(content, flush: true);
        return null;
      } on FileSystemException catch (e) {
        throw HostError('den.fs.write: ${e.message}: $path${e.osError == null ? '' : ' (${e.osError!.message})'}');
      }
  }
  throw HostError('unknown host function $op');
}

/// Places of a status item: the left or right of the footer, or the bar above the input.
const statusPositions = {'left', 'right', 'bar'};

/// The fields of each `den.ui.style` section and the kind of value each takes:
/// `color` (`#rrggbb`), `border` (one of [borderStyles]), `text` or `bool`.
const styleFields = {
  'prompt': {'background': 'color', 'color': 'color'},
  'code': {'border': 'border', 'color': 'color', 'label': 'bool'},
  'bar': {'background': 'color', 'color': 'color'},
  'reply': {'time': 'bool', 'color': 'color'},
  'tool': {'border': 'border', 'color': 'color'},
  'footer': {'model': 'bool', 'separator': 'text'},
};

/// Border styles of a code block frame.
const borderStyles = {'solid', 'rounded', 'double', 'bold', 'dashed', 'dotted'};

/// Checks a `den.ui.style` table against [styleFields]; throws [HostError].
Map<String, Map<String, Object?>> _checkStyle(Object? style) {
  if (style is! Map) throw HostError('den.ui.style: expected a table');
  return {
    for (final MapEntry(key: section, value: fields) in style.entries)
      '$section': {
        for (final MapEntry(key: field, value: value) in _section(section, fields).entries)
          '$field': _checkField('$section.$field', styleFields[section]![field], value),
      },
  };
}

Map<Object?, Object?> _section(Object? section, Object? fields) {
  if (!styleFields.containsKey(section)) throw HostError('den.ui.style: unknown section $section');
  if (fields is! Map) throw HostError('den.ui.style: $section must be a table');
  return fields;
}

Object? _checkField(String name, String? kind, Object? value) {
  final ok = switch (kind) {
    null => throw HostError('den.ui.style: unknown field $name'),
    'color' => value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value),
    'border' => borderStyles.contains(value),
    'text' => value is String,
    _ => value is bool,
  };
  if (ok) return value;
  throw HostError(switch (kind) {
    'color' => 'den.ui.style: $name must be a #rrggbb color',
    'border' => 'den.ui.style: $name must be one of ${borderStyles.join(', ')}',
    'text' => 'den.ui.style: $name must be a string',
    _ => 'den.ui.style: $name must be a boolean',
  });
}

/// Host functions each capability grants. `register`, `emit`, `ui.status`, `ui.style`, `ui.widget`, `ui.insert`, `record`,
/// `name`, `platform`, `cwd`, `date`, `now`, `sleep`, `task`, `unregister`, `cancelled` and `tool.output` need none.
const _capabilityOf = {
  'fs.read': 'fs',
  'fs.write': 'fs',
  'fs.list': 'fs',
  'fs.image': 'fs',
  'fs.temp': 'fs',
  'env': 'env',
  'http': 'http',
  'prompt': 'prompt',
  'secrets': 'secrets',
};

/// `fs:cwd` grants the `fs` host functions, limited to the working directory.
const _fsCwd = 'fs:cwd';

/// Host functions with a prefix, such as `proc.spawn`, need the prefix as capability.
String? _capability(String op) => switch (op) {
  _ when op.startsWith('proc.') => 'proc',
  'http.open' || 'http.read' || 'http.close' => 'http',
  _ when op.startsWith('http.') => 'http.serve',
  _ => _capabilityOf[op],
};

bool _granted(Manifest manifest, String op) {
  final needed = _capability(op);
  if (needed == 'fs' && manifest.capabilities.contains(_fsCwd)) return true;
  return needed == null || manifest.capabilities.contains(needed);
}

/// Whether the `fs` functions of [manifest] stay inside the working directory: it has only `fs:cwd`,
/// or the option [confineFiles] is on and it is one of those that the option counts for.
bool _isConfined(Manifest manifest, {required bool confineFiles}) =>
    !manifest.capabilities.contains('fs') || manifest.confinable && confineFiles;

/// Replaces `args.path` of an `fs` function with its real path inside [cwd].
/// Throws [HostError] for a path outside [cwd].
Map<String, Object?> _confine(String op, Map<String, Object?> args, String cwd) {
  final path = args['path'];
  if (_capabilityOf[op] != 'fs' || path is! String) return args;
  final real = confine(path, cwd);
  if (real == null) throw HostError('den.$op: $path is outside the working directory');
  return {...args, 'path': real};
}

Future<Object?> _denied(LuaExtension ext, String op) =>
    Future.error(HostError('${ext.name}: $op needs the "${_capability(op)}" capability'));

/// The git branch of the repository around [cwd], or the short commit id of a
/// detached HEAD. Null outside git. Reads `.git` files, so it needs no git binary.
String? gitBranch(String cwd) {
  for (Directory? dir = Directory(cwd).absolute; dir != null; dir = dir.parent.path == dir.path ? null : dir.parent) {
    final dotGit = '${dir.path}${Platform.pathSeparator}.git';
    var gitDir = dotGit;
    if (File(dotGit).existsSync()) {
      // A worktree or submodule: `.git` is a file with `gitdir: <path>`.
      final line = File(dotGit).readAsStringSync().trim();
      if (!line.startsWith('gitdir:')) return null;
      final path = line.substring('gitdir:'.length).trim();
      gitDir = File(path).isAbsolute ? path : '${dir.path}${Platform.pathSeparator}$path';
    } else if (!Directory(dotGit).existsSync()) {
      continue;
    }
    final head = File('$gitDir${Platform.pathSeparator}HEAD');
    if (!head.existsSync()) return null;
    final ref = head.readAsStringSync().trim();
    const prefix = 'ref: refs/heads/';
    if (ref.startsWith(prefix)) return ref.substring(prefix.length);
    return ref.length >= 7 ? ref.substring(0, 7) : null;
  }
  return null;
}
