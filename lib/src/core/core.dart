import 'dart:async';
import 'dart:io';

import '../lua/host.dart';
import 'command_list.dart';
import 'command_lists.dart';
import 'commands.dart';
import 'confine.dart';
import 'core_options.dart';
import 'event_log.dart';
import 'extension_command.dart';
import 'extension_set.dart';
import 'extension_ui.dart';
import 'extensions.dart';
import 'file_list.dart';
import 'forms.dart';
import 'git.dart';
import 'history.dart';
import 'hooks.dart';
import 'host_functions.dart';
import 'http.dart';
import 'images.dart';
import 'meter.dart';
import 'preferences.dart';
import 'proc.dart';
import 'protocol.dart';
import 'session_request.dart';
import 'shown_image.dart';
import 'session_views.dart';
import 'settings.dart';
import 'tool_calls.dart';

const systemPrompt =
    '''You are an agent working in a project directory. Use the tools to inspect and change it. Decide the workflow yourself. Be brief.''';

/// The part of the context window from which a compaction can no longer wait.
const _nearlyFull = 0.95;

/// The request that ends the messages of a summary call.
const compactPrompt =
    '''Summarize the conversation above for yourself, so that you can continue the work from the summary alone. Keep the task, decisions, changed files, open steps and facts you will need. Be brief.''';

/// Why a session has no provider yet, and what to do.
const _noProvider =
    'no model is selected; use /model to choose one. '
    'To set up a provider, run `claude auth login`, or add one to ~/.den/providers.json and use /reload';

/// Thinking levels, from least to most reasoning. Each provider maps them to its API.
const thinkingLevels = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh'];

/// How long a switch of the model waits for the list that has its context window.
const _windowTimeout = Duration(seconds: 5);

/// How long [Core.terminate] waits for the running turn and the `stop` handlers.
const terminateTimeout = Duration(seconds: 5);

/// How long [Core.close] waits for the `shutdown` handlers.
const shutdownTimeout = Duration(seconds: 3);

/// The core: runs the agent loop and talks to clients through the client
/// protocol. Clients send messages with [send] and read [messages].
/// `protocol.dart` defines the messages of both.
class Core {
  final CoreOptions options;

  /// The log of the current session. `/new` replaces it.
  EventLog get log => _log;
  EventLog _log;

  /// The loaded extensions. `/reload` replaces them.
  ExtensionSet get loaded => _loaded;
  ExtensionSet _loaded;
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

  /// Prompts that no turn took yet, oldest first.
  final _waiting = <_Prompt>[];

  /// Whether an extension sent a prompt since the running command started.
  var _prompted = false;

  /// Whether the running command failed.
  var _failed = false;

  /// The running command of an extension, which can open a session. Null while there is none.
  SessionOpener? _opener;

  /// Whether the client cancelled the running turn. False between turns.
  var _cancelled = false;
  final _stops = <Future<void>>[];

  late final _ui = ExtensionUi(_out.add);
  late final _forms = Forms(_out.add, cwd: options.cwd);
  late final _commandLists = CommandLists((name) => registry.commands[name], (message) {
    // den can exit while a command still makes its list.
    if (!_out.isClosed) _out.add(message);
  });
  late final _preferences = Preferences(
    options,
    loaded: () => _loaded,
    reload: _reload,
    send: _out.add,
    onError: _error,
  );

  /// The tool calls that run now.
  final calls = RunningCalls();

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
  final _lists = <String, Future<List<Map<String, Object?>>>>{};

  /// Collects the events of the provider call that is running.
  void Function(Map<String, Object?> event)? _emit;

  Core._(this.options, this._log, this._loaded, this._provider);

  /// Loads the bundled and extra extensions, selects the provider and opens a
  /// session, or continues [CoreOptions.resume]. Throws [StateError] when the
  /// session is missing, or the provider: the one the caller names, or any in a
  /// headless run. An interactive session starts without one, with a warning.
  /// [onMessage] gets every core message, also those that come before this returns.
  static Future<Core> start(CoreOptions options, {void Function(Map<String, Object?> message)? onMessage}) async {
    final loaded = await ExtensionSet.load(options, skipBroken: true);
    final registry = loaded.registry;
    final Core core;
    EventLog? opened;
    try {
      final resume = options.resume;
      // Without --provider, a session continues on its own last model, and a
      // new session on the last model of the newest session (as pi does).
      final previous = resume == null && options.provider == null ? EventLog.lastModel(options.sessionDir) : null;
      final log = opened = resume == null ? EventLog.create(options.sessionDir) : _openLog(options, resume);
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
        throw StateError('no provider selected; use --provider <name> (known: $known)');
      }
      if (provider == null && !canWait) {
        // The extension that has the provider may be the one that did not load.
        final skipped = [for (final warning in loaded.warnings) '\n$warning'].join();
        final from = options.provider != null
            ? ''
            : ' (from ${fixed == null ? 'the last session' : '/settings'}; use --provider <name>)';
        throw StateError('unknown provider "$name"$from; known: $known$skipped');
      }
      core = Core._(options, log, loaded, provider);
      core._connect(loaded);
      core._model = options.model;
      core._restoreModel(last, log.warnings, keepModel: true);
      final level = loaded.option('level') as String;
      if (resume == null && level != lastUsed) core._level = level;
      core._level = options.level ?? core._level;
      if (provider == null) log.warnings.add(_noProvider);
      log.warnings.addAll(loaded.warnings);
      if (onMessage != null) core.messages.listen(onMessage);
      await core._startSession(resumed: resume != null, subagentOf: options.parent);
    } catch (_) {
      await loaded.close();
      opened?.close(); // Frees the session: this process can go on, and open it again.
      rethrow;
    }
    if (options.resume != null) core._queueLast(core._lookUpWindow);
    return core;
  }

  /// Lets the extensions of [set] use the running core.
  void _connect(ExtensionSet set) {
    set.core = _CoreFunctions(this);
    set.registry.onToolsChanged = _toolsChanged;
  }

  /// Whether a `tools` message is about to go out.
  bool _toolsWait = false;

  /// Sends the tools once the work at hand is done: an MCP server adds its tools one after another.
  void _toolsChanged() {
    if (_toolsWait) return;
    _toolsWait = true;
    Timer.run(() {
      _toolsWait = false;
      // An extension can still change its tools while den closes.
      if (!_out.isClosed) _sendTools();
    });
  }

  void _sendTools() => _out.add({'type': 'tools', 'tools': _preferences.toolFacts});

  /// Opens the session [id] of the user or of a subagent.
  static EventLog _openLog(CoreOptions options, String id) =>
      EventLog.open([options.sessionDir, options.subagentDir], id);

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
  /// [opened] is what an extension asked for when it opened the session.
  Future<void> _startSession({
    required bool resumed,
    String? forkedFrom,
    String? subagentOf,
    SessionRequest? opened,
  }) async {
    _resumed = resumed;
    // An older den kept the images outside the log.
    if (resumed) _keepImages(imagesNamedIn(log.entries));
    log.append(EntryType.sessionStart, {
      'cwd': options.cwd,
      'provider': _provider?.name,
      if (resumed) 'resumed': true,
      'forked_from': ?forkedFrom,
      'subagent_of': ?subagentOf,
      'opened_from': ?opened?.parent,
    });
    if (!resumed && _model != null) log.append(EntryType.model, _modelData);
    if (opened?.record case final record?) log.append(EntryType.record, {'extension': opened!.from, 'data': record});
    await _fireSessionStart(resumed: resumed);
  }

  /// Before the extensions get their records: who sent a prompt with a record then sees that it did not arrive, and can
  /// send it again.
  void _dropUnrecorded() => _waiting.removeWhere((p) => p.record != null || !p.startsTurn);

  /// Takes the window of the current model from the model list, for a resumed session whose log does not
  /// have it. It runs before the next prompt: with a wrong window, den can compact far too early.
  Future<void> _lookUpWindow() async {
    if (_model == null || _window != null) return;
    _window = await _listedWindow();
    if (_window == null) return;
    _keepWindow();
    await _sendMeter();
  }

  /// Logs a window that den learned after the `model` entry, so that a resumed session starts with it.
  void _keepWindow() {
    final last = _lastModel(log);
    if (last == null || last['provider'] != _provider?.name || last['model'] != _model) return;
    if (_window != null && last['context_window'] != _window) log.append(EntryType.model, _modelData);
  }

  Future<void> _fireSessionStart({required bool resumed, bool reloaded = false}) async {
    _systemParts = null;
    _dropUnrecorded();
    // Those that the old session or the old extensions opened since [_finishStops].
    _forms.close(reloaded ? .reload : .session);
    final payload = {..._sessionStart(resumed: resumed), if (reloaded) 'reloaded': true};
    await _handle(Event.sessionStart, null, (extension) => {...payload, 'records': _recordsOf(extension)});
    await _tell(Event.meter, _meter);
  }

  /// The derived history: what the model gets of the active branch.
  List<Message> get _history => deriveHistory(log.path, images: log.images);

  List<Message> _messagesOf(List<Entry> path, {List<Entry?>? starts}) =>
      messagesOf(path, images: log.images, starts: starts);

  Map<String, int> get _meter => meter(log.path, _contextWindow);

  /// Tells the clients and the extensions how full the context is.
  Future<void> _sendMeter() async {
    _out.add({'type': 'meter', ..._meter});
    await _tell(Event.meter, _meter);
  }

  /// What [extension] wrote on the active branch, with `den.record` or beside a prompt or a tool result, oldest first.
  List<Object?> _recordsOf(String extension) => [
    for (final entry in log.path)
      if (recordOf(entry) case {'extension': final from, 'data': final data} when from == extension) data,
  ];

  /// The messages of [extension] that the model still has, oldest first: a compaction takes them away.
  List<Object?> _sentBy(String extension) => [
    for (final entry in compactedPath(log.path))
      if (entry['type'] == EntryType.message && (entry['data'] as Map)['extension'] == extension)
        (entry['data'] as Map)['text'],
  ];

  Map<String, Object?> _sessionStart({required bool resumed}) => {
    'session_id': log.sessionId,
    'cwd': options.cwd,
    'interactive': options.interactive,
    'tools': options.tools?.toList(),
    'terminal': options.terminal,
    'data_dir': Directory(options.dataDir).absolute.path,
    'resumed': resumed,
    'provider': _provider?.name,
    'model': _model,
    'level': _level,
    // The derived history of a resumed session; empty for a new one.
    'history': resumed ? _history : <Object?>[],
  };

  /// `/reload`: loads every extension and the `.env` file again; the session
  /// goes on. The new set loads before the old one stops, so a broken
  /// extension throws here and changes nothing. Returns a line for the client.
  Future<String> _reload() => _showWork('reload', _replaceExtensions);

  Future<String> _replaceExtensions() async {
    final ExtensionSet next;
    try {
      next = await ExtensionSet.load(options, skipBroken: false);
    } catch (e) {
      throw StateError('$e; the old extensions stay');
    }
    final nextProvider = next.registry.providers[_provider?.name];
    if (_provider != null && nextProvider == null) {
      await next.close();
      throw StateError('provider "${_provider!.name}" is gone; the old extensions stay');
    }
    await _finishStops(.reload);
    // Before the old extensions stop: an error of theirs is one of this reload.
    _out.add({'type': 'reload'});
    await _fireShutdown('reload');
    final old = _loaded;
    _connect(_loaded = next);
    _provider = nextProvider;
    // Before the wait: a `models` message must not get a list that an old provider still loads.
    _lists.clear();
    await old.close();
    // What the old extensions showed goes; `session_start` shows the new.
    _ui.clear();
    _out.add({'type': 'keys', 'keys': registry.keyInfo});
    _sendTools();
    _out.add({'type': 'theme', ..._preferences.look});
    await _fireSessionStart(resumed: true, reloaded: true);
    _out.add({'type': 'loaded', 'loaded': _whatLoaded});
    return ['Reloaded ${next.registry.count} extensions.', ...next.warnings].join('\n');
  }

  /// Waits for the `stop` work of the session that ends, so it cannot reach the next one. Nobody answers its forms any
  /// more, and that work can wait for one.
  Future<void> _finishStops([FormClose why = .session]) {
    _forms.close(why);
    return Future.wait(List.of(_stops));
  }

  /// `/new`: closes the current log and starts a new session in the same
  /// working directory. Sends a new `session` message.
  Future<void> _newSession() async {
    await _finishStops();
    await _begin(EventLog.create(options.sessionDir));
  }

  /// Goes to the new session [next]. Sends a new `session` message.
  Future<void> _begin(EventLog next, {SessionRequest? opened}) async {
    _log.close();
    _log = next;
    await _startSession(resumed: false, opened: opened);
    _out.add(info);
  }

  /// `den.session.open`: starts the session that [request] describes and returns its id. Every check comes before the
  /// change, so after a [HostError] the old session goes on. [_firstPrompt] sends the prompt when the command ended.
  Future<String> _openSession(SessionRequest request) async {
    final SessionRequest(:model, :level, :parent, :prompt) = request;
    if (level != null && !thinkingLevels.contains(level)) {
      throw HostError('unknown thinking level "$level"; known: ${thinkingLevels.join(', ')}');
    }
    if (parent != null && !EventLog.exists([options.sessionDir, options.subagentDir], parent)) {
      throw HostError('no session "$parent"');
    }
    if (prompt != null) await _commandIn(prompt);
    final listed = model == null ? null : await _listed(model.provider, model.name);
    if (model == null && _provider == null && request.sends) throw HostError(_noProvider);
    await _finishStops();
    final next = EventLog.create(options.sessionDir);
    if (model != null) {
      _provider = registry.providers[model.provider];
      _model = model.name;
      _window = listed?['context_window'] as int?;
    }
    _level = level ?? _level;
    await _begin(next, opened: request);
    return log.sessionId;
  }

  /// The command of an extension that the first prompt [text] runs, and its argument; null for other text. Throws
  /// [HostError] for a command that cannot run.
  Future<({ExtensionCommand command, String args})?> _commandIn(String text) async {
    final typed = splitCommand(text.trim());
    if (typed == null) return null;
    final (name, args) = (typed.name, typed.rest ?? '');
    final command = registry.commands[name];
    if (command == null) {
      final ofDen = coreCommands.containsKey(name) || clientCommands.containsKey(name);
      throw HostError(ofDen ? '/$name cannot be the first prompt' : 'unknown command /$name');
    }
    try {
      await _commandLists.check(command, args);
    } on CommandProblem catch (e) {
      throw HostError('$e');
    }
    return (command: command, args: args);
  }

  /// The model [name] as the provider [provider] lists it; null when that has no list, so nobody can tell. Throws
  /// [HostError] for an unknown one.
  Future<Map<String, Object?>?> _listed(String provider, String name) async {
    final from = registry.providers[provider];
    if (from == null) {
      throw HostError('no provider "$provider" for the model "$name"; known: ${registry.providers.keys.join(', ')}');
    }
    final List<Map<String, Object?>>? list;
    try {
      list = await _listOf(from);
    } on LuaError catch (e) {
      throw HostError('cannot list the models of $provider: $e');
    }
    final model = list?.where((m) => m['model'] == name).firstOrNull;
    if (list != null && model == null) throw HostError('unknown model "$provider/$name"; /model shows all');
    return model;
  }

  /// The first prompt of the session that [request] opened, and what a command in it gave as a text.
  Future<({_Prompt? first, String? text})> _firstPrompt(SessionRequest request) async {
    final SessionRequest(:from, :prompt, :message, :label) = request;
    final session = log.sessionId;
    final typed = prompt == null ? null : await _commandIn(prompt);
    _Prompt? first;
    Object? answer;
    if (typed != null) {
      answer = await _commandLists.run(typed.command, typed.args);
      final sender = typed.command.run.extension.name;
      first = _waiting.where((p) => p.session == session && p.from == sender).firstOrNull;
    } else if (prompt != null) {
      first = _Prompt(prompt, from: from, session: session, request: prompt);
    }
    if (message != null) {
      first == null
          ? first = _Prompt(message, label: label, from: from, session: session)
          : first.message = (extension: from, text: message, label: label ?? from);
    }
    if (first != null) _prompted = true;
    return (first: first, text: answer is String ? answer : null);
  }

  /// `/resume <id>`: closes the current log and continues the session [id].
  /// Sends a `session` message with the `transcript` of the old session.
  Future<void> _resume(String id) async {
    if (id.isEmpty) return _fail('/resume: give a session id');
    // The lock refuses the session that is open here too.
    final isOwn = id == _log.sessionId || File(id).existsSync() && FileSystemEntity.identicalSync(id, _log.file.path);
    final next = isOwn ? _log : _openLog(options, id);
    await _finishStops();
    if (next != _log) _log.close();
    _log = next;
    _restoreModel(_lastModel(next), next.warnings);
    await _startSession(resumed: true);
    _out.add(info);
    await _lookUpWindow();
  }

  /// `/fork`: goes on in a new session with a copy of the conversation as it is
  /// now. The old session stays as it is. Its cache still counts for the
  /// provider, because the history is the same.
  Future<void> _fork() async {
    final first = log.path.where((e) => e['type'] == EntryType.user).firstOrNull?['data'] as Map?;
    if (first == null) return _fail('/fork: the session has no prompt yet');
    await _finishStops();
    final title = '${log.name ?? first['label'] ?? first['text']}'.split('\n').first;
    final short = title.length > 60 ? '${title.substring(0, 60).trimRight()}…' : title;
    final next = log.fork(options.sessionDir);
    final from = log.sessionId;
    _log.close();
    _log = next;
    // The name tells the two apart in `/resume`.
    log.append(EntryType.name, {'name': short.endsWith('(fork)') ? short : '$short (fork)'});
    await _startSession(resumed: true, forkedFrom: from);
    _out.add(info);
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
      final again = entry['type'] == EntryType.user && isTyped(data);
      final target = (again ? entry['parent'] : id) as String?;
      if (target == null) throw StateError('nothing comes before that prompt');
      if (target == log.leaf) {
        text = 'Already at this point.';
      } else {
        final kept = {for (final e in pathTo(log.entries, target)) e['id']};
        final left = compactedPath(log.path).where((e) => !kept.contains(e['id'])).toList();
        String? summary;
        if (summarize && _messagesOf(left).isNotEmpty) {
          summary = await _showWork('summary', () => _summarize(_messagesOf(left)));
        }
        // Only now, because it closes the forms: without the summary, the user stays here and can still answer them.
        await _finishStops();
        final model = _lastModel(log);
        log.append(EntryType.branch, {'from': log.leaf, 'summary': ?summary}, parent: target);
        // The model stays; the other branch may have ended on another one.
        if (model != null && '${_lastModel(log)}' != '$_modelData') log.append(EntryType.model, _modelData);
        // One can have opened while the `stop` work ended.
        _forms.close(.session);
        _dropUnrecorded();
        final payload = {'session_id': log.sessionId, 'history': _history};
        await _handle(Event.branch, null, (extension) => {...payload, 'records': _recordsOf(extension)});
        await _tell(Event.meter, _meter);
        _resumed = true;
        _out.add({...info, if (again) 'draft': data['label'] ?? data['text']});
      }
    } catch (e) {
      _error('/tree: $e');
    }
    _out.add({'type': 'command_end', 'name': 'tree', 'text': text});
  }

  /// The sessions of the working directory, the one used last first: `{id, label, ts, parent, kind}` (ts: the last
  /// prompt). The label is the session name, or the first prompt. A session with neither is left out, and so is a
  /// subagent that does not know its parent. The parent of another one can be gone.
  List<Map<String, Object?>> get sessions {
    final found = [
      ...EventLog.summaries(options.sessionDir),
      ...EventLog.summaries(options.subagentDir).where((s) => s.kind != null),
    ].where((s) => isSameDirectory(s.cwd, options.cwd) && s.label != null);
    // With `--session-dir`, both directories can be the same one.
    final all = {for (final s in found) s.id: s}.values.toList();
    all.sort((a, b) => (b.used ?? '').compareTo(a.used ?? ''));
    return [
      for (final s in all) {'id': s.id, 'label': s.label, 'ts': s.used, 'parent': ?s.parent, 'kind': ?s.kind},
    ];
  }

  /// Core-to-client messages. Subscribe before sending a prompt.
  Stream<Map<String, Object?>> get messages => _out.stream;

  /// Sends a client message to the core. Commands run one after another; a prompt joins the running turn.
  /// A message with a missing or wrong field gives an `error` and does nothing else.
  void send(Map<String, Object?> message) {
    if (clientMessageProblem(message) case final problem?) return _error(problem);
    switch (message['type']) {
      case 'prompt':
        _prompt(_Prompt(message['text'] as String));
      case 'take_back':
        final last = _waiting.where((p) => p.from == null).lastOrNull;
        _waiting.remove(last);
        _out.add({'type': 'taken_back', 'text': last?.text});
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
          await _tell(Event.model, _modelChanged());
        });
      case 'model':
        _enqueue(() => _switch(message['provider'] as String, message['model'] as String?));
      case 'session':
        // Who asks may have missed the start of the session.
        _out.add({...info, 'transcript': _transcript});
      case 'sessions':
        _out.add({'type': 'sessions', 'sessions': sessions});
      case 'models':
        _sendModels();
      case 'tree':
        final id = message['go'];
        id == null
            ? _out.add({'type': 'tree', ...treeOf(log.entries, log.leaf)})
            : _enqueue(() => _go(id, summarize: message['summarize'] == true));
      case 'context':
        unawaited(_sendContext());
      case 'extensions':
        final changes = message['set'];
        changes is Map ? _enqueue(() => _preferences.setExtensions(changes)) : _preferences.sendExtensions();
      case 'settings':
        switch (message['set']) {
          case final List<Object?> changes:
            // This changes only the file. So it does not wait for the end of a turn, and never replaces a newer change.
            final saved = _preferences.saveOptions(changes);
            if (message['apply'] != false) _enqueue(() => _preferences.applyOptions(saved: saved));
          default:
            _preferences.sendOptions();
        }
      case 'widgets':
        _preferences.placeWidgets(message['set']);
      case 'commands':
        final all = [...coreCommands.values, for (final c in registry.commands.values) c.command]
          ..sort((a, b) => a.name.compareTo(b.name));
        _out.add({
          'type': 'commands',
          'commands': [for (final command in all) command.toJson()],
        });
      case 'choices':
        unawaited(_sendChoices(message['command'] as String, message['subcommand'] as String?));
      case 'list':
        unawaited(_commandLists.sendNow(message['command'] as String));
      case 'action':
        final (command, key, row) = (message['command'], message['key'], message['row']);
        unawaited(_commandLists.act(command as String, key as String, row as String));
      case 'form_answer':
        _answerForm(message);
      case 'files':
        unawaited(_sendFiles(message['directory'] as String?));
      case 'cancel':
        _cancel(_terminated ? .exit : .cancelled);
      default:
        _error('unknown client message ${message['type']}');
    }
  }

  /// Stops the running turn, if any. Its forms close for the reason [why].
  void _cancel([FormClose why = .cancelled]) {
    final turn = _procs.turn;
    if (turn == null) return;
    _cancelled = true;
    _forms.close(why, turn: turn);
    _procs.cancel();
    _http.cancel();
  }

  /// Ends a form. A cancel stops the turn that waits for it too, so every client does the same.
  void _answerForm(Map<String, Object?> message) {
    try {
      final turn = _forms.answer(message);
      if (message['action'] == 'cancel' && turn != null && identical(turn, _procs.turn)) _cancel();
    } on HostError catch (e) {
      _error('client message form_answer: ${e.message}');
    }
  }

  /// Asks the extension at once, also during a turn: the user is typing. Without choices the client shows none.
  Future<void> _sendChoices(String name, String? subcommand) async {
    final asked = registry;
    var choices = const <Choice>[];
    try {
      choices = await asked.commands[name]?.choicesOf(subcommand) ?? const [];
    } catch (e) {
      // A reload or the exit can close the extension first.
      if (asked == registry && _closing == null) _error('${['/$name', ?subcommand].join(' ')}: $e');
    }
    if (_out.isClosed) return;
    _out.add({
      'type': 'choices',
      'command': name,
      'subcommand': ?subcommand,
      'choices': [for (final choice in choices) choice.toJson()],
    });
  }

  Future<void> _sendFiles(String? directory) async {
    final files = directory == null
        ? await listFiles(_procs, options.cwd)
        : await listDirectoryNames(resolvePath(directory, options.cwd));
    if (_closing == null) _out.add({'type': 'files', 'directory': directory, 'files': files});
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
    _queueLast(() {
      _pending--;
      return work();
    });
  }

  /// Puts [work] at the end of the queue. A failure is reported and never stops the queue.
  void _queueLast(Future<void> Function() work) {
    _queue = _queue.then((_) => work()).catchError((Object e) => _error('$e'));
  }

  /// Runs [prompt] as a turn, or lets the running turn take it (see [_steer]).
  /// Behind a queued command it only waits: `/new` and then a prompt means the new session. One with a record belongs
  /// to this session, so it still joins the turn that runs before the command.
  void _prompt(_Prompt prompt) {
    prompt.joins = _pending == 0 || prompt.record != null;
    _waiting.add(prompt);
    if (!prompt.startsTurn) return;
    Future<void> start() async {
      // The running turn took it, or the client took it back.
      if (!_waiting.remove(prompt)) return;
      await _start(prompt);
    }

    prompt.joins ? _queueLast(start) : _enqueue(start);
  }

  /// Runs the turn of [prompt]. Drops a prompt that an extension sent to an
  /// earlier session, or that comes at exit, when nobody would see the turn. After [terminate], drops any.
  Future<void> _start(_Prompt prompt) async {
    if (_terminated || prompt.from != null && (_closing != null || prompt.session != log.sessionId)) return;
    if (_provider == null) {
      // The prompt stays out of the log: no model ever saw it.
      _error(_noProvider, endsTurn: true);
      return _out.add({'type': 'turn_end', 'text': null});
    }
    await Processes.insideTurn(() => _turn(prompt));
  }

  /// Adds the prompts that came in during the turn to the history. Runs only
  /// after the tool calls of a reply, where a provider accepts a user message.
  /// With [atStart], before the first reply, only those that cannot start a turn.
  Future<void> _steer({bool atStart = false}) async {
    while (true) {
      final next = _waiting.where((p) => atStart ? !p.startsTurn : p.joins).firstOrNull;
      if (next == null) return;
      _waiting.remove(next);
      final prompt = await _rewritten(next);
      _logPrompt(prompt, steered: true);
      await _tell(Event.steer, {'prompt': prompt.text});
    }
  }

  /// [prompt] after the `prompt` handlers. Clients go on showing what was sent.
  Future<_Prompt> _rewritten(_Prompt prompt) async {
    final PromptAnswer start = (text: prompt.text, notes: prompt.notes, receiver: null);
    final (:text, :notes, :receiver) = await _handle(Event.prompt, start, (_) => const {});
    if (text == prompt.text) return prompt;
    return _Prompt(
      text,
      label: prompt.label ?? prompt.text,
      from: receiver ?? prompt.from,
      notes: notes,
      request: prompt.request,
      received: receiver != null,
      record: prompt.record,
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
    // First the message: when the log cannot be written, a client must still know whose turn fails.
    _out.add({'type': 'prompt', ...data, 'steered': steered, if (prompt.received) 'received': true});
    log.append(EntryType.user, {...data, 'record': ?prompt.record});
  }

  /// Sends a `models` message at once, and one more after each provider answered. They ask at the same time, and a
  /// later message only adds models at the end. A provider whose list fails shows at its default, after an `error`.
  void _sendModels() {
    final models = <Map<String, Object?>>[];
    final loading = registry.providers.keys.toSet();
    void tell() => _out.add({
      'type': 'models',
      'models': [...models],
      if (loading.isNotEmpty) 'loading': [...loading],
    });
    Future<void> ask(Provider p) async {
      List<Map<String, Object?>>? list;
      Object? failure;
      try {
        list = await _listOf(p);
      } on LuaError catch (e) {
        failure = e;
      }
      // den can exit while a provider still answers.
      if (_out.isClosed) return;
      if (failure != null) _error('provider ${p.name}: cannot list its models: $failure');
      models.addAll(
        list == null || list.isEmpty
            ? [
                {'provider': p.name, 'model': null},
              ]
            : list,
      );
      loading.remove(p.name);
      tell();
      // The list can have the window of the current model, which a new session does not look up at its start.
      if (p == _provider) _queueLast(_lookUpWindow);
    }

    tell();
    registry.providers.values.toList().forEach(ask);
  }

  /// The models of [p] as `{provider, model, name, context_window}`, asked
  /// once and kept, unless it fails. Null when [p] has no list. Throws [LuaError].
  Future<List<Map<String, Object?>>?> _listOf(Provider p) async {
    final handler = p.models;
    if (handler == null) return null;
    final list = _lists[p.name] ??= _askList(p.name, handler);
    try {
      return await list;
    } on LuaError {
      if (identical(_lists[p.name], list)) _lists.remove(p.name);
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> _askList(String provider, Handler handler) async {
    final answer = await handler.call(const []);
    if (answer is! List) throw LuaError('models must return a list');
    return [
      for (final m in answer)
        if (m is Map && m['id'] is String)
          {
            'provider': provider,
            'model': m['id'],
            if (m['name'] is String) 'name': m['name'],
            if (m['context_window'] case final int w when w > 0) 'context_window': w,
          },
    ];
  }

  /// Switches to [name] and [model] (null: its default) from the next turn.
  /// The meter takes the window of the new model, from the model list if it
  /// has one; the next turn compacts first when the history no longer fits.
  Future<void> _switch(String name, String? model) async {
    final next = registry.providers[name];
    if (next == null) return _error('unknown provider "$name"; known: ${registry.providers.keys.join(', ')}');
    _provider = next;
    _model = model;
    _window = null;
    _window = await _listedWindow();
    await _tell(Event.model, _modelChanged());
    await _sendMeter();
  }

  /// The window of the current model in the list of its provider. Null without one: the
  /// provider's registered window then stands until its first reply. A provider that hangs must not hold the next prompt.
  Future<int?> _listedWindow() async {
    final provider = _provider;
    if (provider == null) return null;
    try {
      final listed = (await _listOf(provider).timeout(_windowTimeout))?.where((m) => m['model'] == _model).firstOrNull;
      return listed?['context_window'] as int?;
    } on LuaError {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// Records the provider, model and level in a `model` entry and tells the
  /// client. Returns the payload for the `model` hooks.
  Map<String, Object?> _modelChanged() {
    final data = _modelData;
    log.append(EntryType.model, data);
    _out.add({'type': 'model', ...data});
    return data;
  }

  /// The entries of the active branch that clients can show.
  List<Map<String, Object?>> get _transcript {
    final path = log.path;
    return [
      for (final (i, entry) in path.indexed)
        if (entry['type'] == EntryType.compact)
          {...entry, 'data': compactionOf(path.sublist(0, i + 1))}
        else if (entry['type'] != EntryType.record && !_isHidden(entry))
          withoutRecord(entry),
    ];
  }

  /// Whether clients do not get the message [entry]: one of `before_turn`, which has no label.
  static bool _isHidden(Entry entry) => entry['type'] == EntryType.message && (entry['data'] as Map)['label'] == null;

  /// The `session` message that follows a change of the session or the branch. It has the transcript only when the
  /// session is resumed: the clients see a new one from its start. The answer to a client that asks always has it.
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
    ..._ui.info,
    'widget_places': _preferences.places,
    ..._preferences.look,
    'keys': registry.keyInfo,
    'tools': _preferences.toolFacts,
    'loaded': _whatLoaded,
    'forms': _forms.open,
    'meter': _meter,
    if (_resumed) 'transcript': _transcript,
    'warnings': log.warnings,
  };

  /// What loaded, by kind: what the extensions tell, then the extensions. Null when the user turned it off.
  List<Map<String, Object?>>? get _whatLoaded => _option('show_loaded') == true
      ? [
          ..._ui.loaded,
          {'kind': 'extensions', 'items': _loaded.loadedItems},
        ]
      : null;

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
    // Nobody is there to answer.
    if (_forms.waits(_procs.turn)) _cancel(.exit);
    _forms.close(.exit);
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
      _tell(Event.shutdown, {'reason': reason}).timeout(shutdownTimeout, onTimeout: () {});

  Future<void> _turn(_Prompt sent) async {
    _procs.turn = {};
    _http.turn = {};
    try {
      final prompt = await _rewritten(sent);
      _logPrompt(prompt, steered: false);
      final context = await _contribute(prompt.text);
      _systemParts = context.system;
      for (final message in context.messages) {
        log.append(EntryType.message, {'extension': message.extension, 'text': message.text});
      }
      if (sent.message case final message?) _addMessage(message);
      await _steer(atStart: true);
      final system = [systemPrompt, for (final part in context.system) part.text].join('\n\n');
      var text = '';
      String? stopReason;
      while (true) {
        if (!_cancelled) await _beforeReply();
        if (!_cancelled) await _autoCompact();
        if (_cancelled) break;
        final reply = await _ask(system, _history);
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
        _keepWindow();
        await _sendMeter();
        if (reply.toolCalls.isEmpty) {
          stopReason = reply.stopReason;
          break;
        }
        for (final call in reply.toolCalls) {
          if (_cancelled) break;
          await _runTool(call);
        }
        if (_cancelled) break;
        await _steer();
      }
      if (_cancelled) _error('cancelled', endsTurn: true);
      _out.add({'type': 'turn_end', 'text': text, 'stop_reason': ?stopReason});
      _stop({'text': text});
    } catch (e) {
      _error('$e', endsTurn: true);
      _out.add({'type': 'turn_end', 'text': null});
      _stop({'text': null, 'error': '$e'});
    } finally {
      _cancelled = false;
      _procs.turn = null;
      _http.turn = null;
    }
  }

  /// What the `before_turn` handlers add for the model, in load order.
  /// With [preview], only those run that change nothing. A cancel of the turn stops the others.
  Future<TurnContext> _contribute(String prompt, {bool preview = false}) => _handle(
    Event.beforeTurn,
    noContext,
    (extension) => {
      'prompt': prompt,
      'name': log.name,
      'first_prompt': firstTyped(log.entries),
      'sent': _sentBy(extension),
    },
    when: (handler) => preview ? registry.previews.contains(handler) : !_cancelled,
  );

  /// What the running or the last turn added to the system prompt. Null before the first turn of a
  /// session, and after a change of the extensions.
  List<Contribution>? _systemParts;

  /// Sends the `context` message: all that the model gets, in parts.
  Future<void> _sendContext() async {
    final sent = _systemParts;
    final (:system, :messages) = sent == null
        ? await _contribute('', preview: true)
        : (system: sent, messages: const <Contribution>[]);
    final parts = contextParts(
      system: [(extension: 'den', title: null, text: systemPrompt), ...system],
      tools: _requestTools,
      path: log.path,
      next: messages,
    );
    _out.add({'type': 'context', 'parts': parts, 'sent': sent != null, 'meter': _meter});
  }

  /// Fires `stop` after a turn, a failed one too. Slow `stop` work (memory retain) must not hold
  /// the prompt back, so the turn does not wait for it; [close] does.
  void _stop(Map<String, Object?> payload) {
    _keepStop(
      Processes.outsideTurn(() => _tell(Event.stop, payload)).then<void>((_) {}, onError: (Object e) => _error('$e')),
    );
  }

  /// Lets a change of the session and [close] wait for [work] beside the turns.
  void _keepStop(Future<void> work) {
    _stops.add(work);
    work.whenComplete(() => _stops.remove(work));
  }

  /// Gives the end of the form [ended] to [handler], beside the turns. A change of the session waits for that, so what
  /// the handler writes goes into the session of the form.
  void _whenFormEnds(Future<FormResult> ended, Handler handler, Registry owner) =>
      _keepStop(Processes.outsideTurn(() => ended.then((result) => _task(handler, owner, [result]))));

  /// With no model set, takes [answered], the model that answered, as the
  /// model of the session, so the bar names it and the next start uses it.
  Future<void> _pin(String? answered) async {
    if (_model != null || answered == null) return;
    _model = answered;
    await _tell(Event.model, _modelChanged());
  }

  Future<void> _command(String name, String args) async {
    Object? answer;
    _Prompt? first;
    _prompted = _failed = false;
    _commandLists.begin(name);
    try {
      if (registry.commands[name] case final extension?) {
        (:answer, :first) = await _extensionCommand(extension, args);
      } else if (coreCommands[name]?.read(args) case final call?) {
        if (call.problem(const []) case final problem?) throw CommandProblem(problem);
        answer = await _coreCommand(name, call.value);
      } else {
        _fail('unknown command /$name');
      }
    } on CommandProblem catch (e) {
      _fail('$e');
    } catch (e) {
      _fail('/$name: $e');
    }
    _out.add({
      'type': 'command_end',
      'name': name,
      'text': answer is String ? answer : null,
      if (answer is CommandList) 'list': answer.json,
      if (_prompted) 'prompted': true,
      if (_failed) 'failed': true,
    });
    if (answer is CommandList) _commandLists.end(name);
    // At once, so nothing that the user sent meanwhile comes before it in the new session.
    if (first != null) {
      _waiting.remove(first);
      await _start(first);
    }
  }

  /// Runs [command]. When it opened a session, [first] is the first prompt there, which did not start yet.
  Future<({Object? answer, _Prompt? first})> _extensionCommand(ExtensionCommand command, String args) async {
    final opener = _opener = SessionOpener(command.run.extension);
    final Object? answer;
    try {
      answer = await _commandLists.run(command, args);
    } finally {
      // A task of the command can try again after an error.
      while (opener.running != null) {
        await opener.running;
      }
      _opener = null;
    }
    final opened = opener.opened;
    if (opened == null) return (answer: answer, first: null);
    final (:first, :text) = await _firstPrompt(opened);
    return (answer: answer ?? text, first: first);
  }

  /// Runs one of [coreCommands] with the [argument] that it accepts. Returns a line for the client, or null.
  Future<String?> _coreCommand(String name, String argument) async {
    switch (name) {
      case 'compact':
        if (!await _compact(manual: true)) _fail('/compact: nothing to compact');
      case 'new':
        await _newSession();
      case 'resume':
        await _resume(argument);
      case 'fork':
        await _fork();
      case 'name':
        _setName(argument);
      case 'reload':
        return _reload();
    }
    return null;
  }

  /// Names the session: appends a `name` entry and tells clients.
  void _setName(String name) {
    log.append(EntryType.name, {'name': name});
    _out.add({'type': 'name', 'name': name});
  }

  /// Gives the model what the `before_reply` handlers add, at this point of the running turn. Clients show it as a
  /// prompt of the extension: what steers the model inside a turn must not be a surprise to the user.
  Future<void> _beforeReply() async {
    final messages = await _handle(
      Event.beforeReply,
      const <Steering>[],
      (extension) => {..._meter, 'compact_at': _compactAt, 'sent': _sentBy(extension)},
      when: (_) => !_cancelled,
    );
    messages.forEach(_addMessage);
  }

  /// Gives [message] to the model at this point of the turn, and shows it.
  void _addMessage(Steering message) {
    final (:extension, :text, :label) = message;
    log.append(EntryType.message, {'extension': extension, 'text': text, 'label': label});
    _out.add({'type': 'prompt', 'text': text, 'label': label, 'from': extension, 'steered': true});
  }

  /// The tokens at which den compacts: the option `compact_at` is a percentage of the context window.
  int get _compactAt => ((_option('compact_at') as int) / 100 * _contextWindow).ceil();

  /// Compacts when the meter reaches the option `compact_at` (percent) of the context window.
  /// A failed compaction is reported; the turn goes on.
  Future<void> _autoCompact() async {
    // Without a known size, den cannot tell how full the context is.
    if (_contextWindow <= 0 || _meter['used']! < _compactAt) return;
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

  /// Replaces the start of the conversation with a summary. By default that is everything before the last user
  /// prompt, and the provider writes the summary. A `before_compact` handler can give the summary, choose the first
  /// message that stays, or postpone: not when the user asked ([manual]) or the context is nearly full.
  /// The `compact` hook can change the summary. Appends one `compact` entry.
  /// Returns false when there was nothing new to compact, or a handler postponed.
  Future<bool> _compact({bool manual = false}) async {
    final path = compactedPath(log.path);
    final starts = <Entry?>[];
    final before = _meter;
    final event = {...before, 'manual': manual, 'messages': _messagesOf(path, starts: starts)};
    Future<CompactAnswer?> ask() => _handle(Event.beforeCompact, null, (_) => event);
    final full = before['used']! >= before['limit']! * _nearlyFull;
    // A handler can be slow, so clients learn of the compaction before it runs.
    if (manual || full) return _showWork('compact', () async => _replaceStart(path, starts, await ask()));
    // Here it can postpone, and then clients must not show a compaction.
    final answer = await ask();
    if (answer != null && answer.postpone) return false;
    return _showWork('compact', () => _replaceStart(path, starts, answer));
  }

  /// The part of [_compact] after the [answer] of the handlers. [starts]: the entry of [path] that began each message.
  Future<bool> _replaceStart(List<Entry> path, List<Entry?> starts, CompactAnswer? answer) async {
    final range = path.sublist(0, _firstKept(path, starts, answer?.keep));
    // Else the range holds at most an earlier summary.
    if (!range.any((e) => e['type'] == EntryType.user || e['type'] == EntryType.assistant)) return false;
    final messages = _messagesOf(range);
    final written = answer?.summary ?? await _summarize(messages);
    if (_cancelled) throw StateError('cancelled');
    final (from, to) = (range.first['id'], range.last['id']);
    final replaced = {'summary': written, 'messages': messages, 'from': from, 'to': to};
    final summary = await _handle(Event.compact, written, (_) => replaced);
    log.append(EntryType.compact, {'from': from, 'to': to, 'summary': summary});
    _out.add({'type': 'compact', ...compactionOf(log.path)});
    await _sendMeter();
    return true;
  }

  /// The index in [path] of the first entry that a compaction keeps. [keep] is the number of a message, from 1, as
  /// an extension gives it, and [starts] the entry that began each message. Without a [keep] that can be: the last
  /// user prompt, or the end of a path without one.
  int _firstKept(List<Entry> path, List<Entry?> starts, int? keep) {
    if (keep == starts.length + 1) return path.length;
    if (keep != null) {
      final start = keep >= 1 && keep <= starts.length ? starts[keep - 1] : null;
      // A provider refuses results without their calls.
      if (start != null && start['type'] != EntryType.toolResult) return path.indexOf(start);
      _error('before_compact: message $keep cannot be the first to keep');
    }
    final prompt = path.lastIndexWhere((e) => e['type'] == EntryType.user);
    return prompt < 0 ? path.length : prompt;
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
          'tools': stream ? [for (final t in _requestTools) t.schema] : const <Object?>[],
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

  /// The tools in a request. The deferred ones are not in it while another tool finds them (ADR 0040).
  List<Tool> get _requestTools {
    final offered = _offeredTools;
    if (!offered.any((tool) => tool.findsDeferred)) return offered;
    return offered.where((tool) => tool.deferred == null).toList();
  }

  /// The tools that can be called, by name: they stand at the start of a request, and the order in which they
  /// registered can differ after a resume. MCP servers register theirs when they answer.
  List<Tool> get _offeredTools =>
      registry.tools.values.where((t) => _offers(t.name)).toList()..sort((a, b) => a.name.compareTo(b.name));

  bool _offers(Object? tool) => options.tools?.contains(tool) ?? true;

  /// Runs a call of the model, or an inner call, which has a `parent`: the handlers and the limits are the same. Only
  /// the entry types differ, so that nothing takes an inner call for a part of the conversation (ADR 0040).
  Future<ToolResultData> _runTool(ToolCallData call) async {
    final parent = call['parent'];
    log.append(parent == null ? EntryType.toolCall : EntryType.innerCall, call);
    _out.add({'type': 'tool_call', ...call});
    final blocked = await _handle(Event.toolCall, null, (_) => call);
    final tool = _offers(call['name']) ? registry.tools[call['name']] : null;
    Map<String, Object?> result;
    if (blocked != null) {
      result = {'content': 'blocked: $blocked', 'is_error': true};
    } else if (tool == null) {
      result = {'content': 'unknown tool "${call['name']}"', 'is_error': true};
    } else if (_cancelled) {
      // The cancel came while the handlers ran.
      result = {'content': 'cancelled', 'is_error': true};
    } else {
      result = await calls.run(tool, call['input'], call['id'], parent: parent);
    }
    final record = result.remove('record');
    result = await _handle(Event.toolResult, {
      'id': call['id'],
      ...result,
    }, (_) => {'name': call['name'], 'parent': ?parent});
    final data = {'id': call['id'], 'parent': ?parent, ...result};
    // The model sees an image of an inner call only when the outer result names it too.
    if (parent == null) _keepImages(imageIds(result['images']));
    log.append(parent == null ? EntryType.toolResult : EntryType.innerResult, {
      ...data,
      if (record != null) 'record': {'extension': tool!.run.extension.name, 'data': record},
    });
    _out.add({'type': 'tool_result', ...data});
    return result..remove('id');
  }

  /// Puts the images [ids] into the log, if it does not have them. One that is gone stays out.
  void _keepImages(Iterable<String> ids) {
    for (final id in ids.toSet().difference(log.images)) {
      if (_loaded.images.find(id) case final data?) log.addImage(id, data);
    }
  }

  /// [runHandlers] on the loaded extensions. A failed handler becomes an error message.
  Future<T> _handle<T>(
    Event<T> event,
    T start,
    Map<String, Object?> Function(String extension) payload, {
    bool Function(Handler handler)? when,
  }) => runHandlers(registry, event, start, payload: payload, onError: _error, when: when);

  /// Tells every handler of [event] the same, for an event that takes no answer.
  Future<void> _tell(Event<void> event, Map<String, Object?> payload) => _handle(event, null, (_) => payload);

  /// Runs a `den.task` function on its own. Its extension can close first, at `/reload` or at exit.
  Future<void> _task(Handler task, Registry owner, [List<Object?> arguments = const []]) async {
    try {
      await task.call(arguments);
    } on LuaError catch (e) {
      if (owner == registry && _closing == null) _error('${task.extension.name}: task failed: $e');
    }
  }

  /// Runs [work] and tells the clients meanwhile what den does.
  Future<T> _showWork<T>(String kind, Future<T> Function() work) async {
    _out.add({'type': 'work', 'kind': kind});
    try {
      return await work();
    } finally {
      _out.add({'type': 'work'});
    }
  }

  /// Reports why the running command failed.
  void _fail(String message) {
    _failed = true;
    _error(message);
  }

  /// Tells the client, also when the log cannot be written, such as on a full disk. [endsTurn]: a turn failed or was
  /// cancelled, so this is the reason why its prompt has no answer.
  void _error(String message, {bool endsTurn = false}) {
    if (_out.isClosed) return;
    final data = {'message': message, if (endsTurn) 'ends_turn': true};
    try {
      log.append(EntryType.error, data);
    } on FileSystemException {
      // The write that matters failed too, and that is an error of its own.
    }
    _out.add({'type': 'error', ...data});
  }
}

/// Serves the host functions that need the running [Core].
class _CoreFunctions implements CoreFunctions {
  final Core _core;
  _CoreFunctions(this._core);

  @override
  ExtensionUi get ui => _core._ui;

  @override
  String get dataDir => _core.options.dataDir;

  @override
  bool isReplaced(HostCall call) => call.set != _core._loaded;

  @override
  void emit(HostCall call) {
    final emit = _core._emit;
    if (emit == null) throw HostError('emit: no provider call is running');
    emit(call.args);
  }

  @override
  void startTask(HostCall call) =>
      unawaited(_core._task(Handler(call.ext, call.args['handler'] as int), call.set.registry));

  @override
  void prompt(HostCall call) {
    final HostCall(:args, :ext) = call;
    final (text, label) = (args['text'], args['label']);
    if (text is! String || text.trim().isEmpty) throw HostError('den.prompt: text must be a string with content');
    if (label is! String?) throw HostError('den.prompt: label must be a string');
    final (note, request) = (args['note'], args['request']);
    if (note is! String? || request is! String?) throw HostError('den.prompt: note and request must be strings');
    final record = args['record'];
    if (record is! Map?) throw HostError('den.prompt: record must be a table with names');
    final startsTurn = args['starts_turn'] ?? true;
    if (startsTurn is! bool) throw HostError('den.prompt: starts_turn must be true or false');
    // The text can be for a session that `/new` replaced meanwhile.
    if (args['session'] case final id? when id != _core.log.sessionId) return;
    if (isReplaced(call)) return;
    if (startsTurn) _core._prompted = true;
    _core._prompt(
      _Prompt(
        text,
        label: label,
        from: ext.name,
        session: _core.log.sessionId,
        notes: [?note],
        request: request,
        record: record == null ? null : {'extension': ext.name, 'data': record},
        startsTurn: startsTurn,
      ),
    );
  }

  @override
  Future<String> openSession(HostCall call) async {
    if (_core._procs.turn != null) throw HostError('den.session.open does not work during a turn');
    final opener = _core._opener;
    // Only there the queue of the core waits for it.
    if (opener == null || opener.extension != call.ext) {
      throw HostError('den.session.open works only in a command that the user runs');
    }
    if (opener.opened != null || opener.running != null) {
      throw HostError('den.session.open: a command opens one session');
    }
    final ended = Completer<void>();
    opener.running = ended.future;
    try {
      final request = SessionRequest.from(call.manifest, call.args);
      final id = await _core._openSession(request);
      opener.opened = request;
      return id;
    } on HostError catch (e) {
      throw HostError('den.session.open: ${e.message}');
    } finally {
      opener.running = null;
      ended.complete();
    }
  }

  @override
  List<Message> get history => _core._history;

  @override
  void listChanged(HostCall call) {
    if (isReplaced(call)) return;
    final name = call.args['command'];
    if (_core.registry.commands[name]?.run.extension != call.ext) {
      throw HostError('den.ui.list_changed: this extension has no command "$name"');
    }
    _core._commandLists.change(name as String);
  }

  @override
  void record(HostCall call) {
    final data = call.args['data'];
    if (data is! Map) throw HostError('den.record: data must be a table with names');
    if (!isReplaced(call)) _core.log.append(EntryType.record, {'extension': call.ext.name, 'data': data});
  }

  @override
  bool nameSession(HostCall call) {
    final text = call.args['text'];
    // The name goes to the terminal: no control or text direction characters.
    final name = text is String
        ? text.replaceAll(RegExp(r'[\s\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]+'), ' ').trim()
        : '';
    if (name.isEmpty) throw HostError('den.name: text must be a string with content');
    // The text can be for a session that `/new` replaced meanwhile.
    if (call.args['session'] case final id? when id != _core.log.sessionId) return false;
    // A name that is there can be the one of the user.
    if (_core.log.name != null || isReplaced(call)) return false;
    _core._setName(name);
    return true;
  }

  @override
  Future<Object?> form(HostCall call) async {
    if (!call.set.showsForms) {
      throw HostError('den.ui.form: this client cannot show forms; ask den.ui.shows_forms() first');
    }
    final onEnd = call.args['on_end'];
    if (onEnd != null && !call.set.showsBackgroundForms) {
      throw HostError('den.ui.form: this client cannot show forms in the background');
    }
    final form = checkForm(
      call.args['form'],
      fileOf: (path) => call.set.fileOf(call.manifest, 'the image of a preview', path),
    );
    final closing = _core._closing != null;
    final FormClose? gone = closing ? .exit : (isReplaced(call) ? .reload : null);
    if (onEnd is int) {
      final ended = gone != null
          ? Future.value(gone.result)
          : _core._forms.ask(call.ext.name, {...form, 'background': true});
      _core._whenFormEnds(ended, Handler(call.ext, onEnd), call.set.registry);
      return null;
    }
    final turn = call.set.procs.turnOfCaller;
    if (closing && turn != null) _core._cancel(.exit);
    if (gone != null) return gone.result;
    if (turn != null && _core._cancelled) return FormClose.cancelled.result;
    return _core._forms.ask(call.ext.name, form, turn: turn);
  }

  @override
  Future<String> showImage(HostCall call) async {
    final image = await ShownImage.of(call.args, call.set.cwd);
    if (isReplaced(call)) return image.path;
    final data = image.data(from: call.ext.name);
    _core.log.append(EntryType.shownImage, data);
    _core._out.add({'type': 'shown_image', ...data});
    return image.path;
  }

  @override
  bool get cancelled => _core._cancelled;

  @override
  String? imageData(String id) => _core.log.imageData(id);

  @override
  List<Map<String, Object?>> get tools => [for (final tool in _core._offeredTools) tool.info];

  @override
  Future<Map<String, Object?>> deferredTools(HostCall call) async {
    final group = call.args['group'];
    if (group is! String?) throw HostError('den.deferred_tools: group must be a string');
    final notes = await _core._handle(Event.deferredTools, const <String>[], (_) => {'group': group});
    final tools = _core._offeredTools.where(
      (tool) => tool.deferred != null && (tool.deferred == group || group == null),
    );
    return {
      'tools': [for (final tool in tools) tool.info],
      'notes': notes,
    };
  }

  @override
  Future<List<ToolResultData>> runTools(HostCall call) async {
    if (_core._cancelled) throw HostError('cancelled');
    final results = await _core.calls.runInner(call, _core._runTool);
    // The tool that asked must stop too.
    if (_core._cancelled) throw HostError('cancelled');
    return results;
  }

  @override
  Future<void> toolOutput(HostCall call) async {
    final id = call.args['id'];
    final text = await runHandlers(
      call.set.registry,
      Event.toolOutput,
      '${call.args['text'] ?? ''}',
      payload: (_) => {'id': id},
      onError: _core._error,
      // The Lua state of the tool's own extension is busy running the tool.
      when: (handler) => handler.extension != call.ext,
    );
    if (text.isNotEmpty) _core._out.add({'type': 'tool_output', 'id': id, 'text': text});
  }
}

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

  /// The record `{extension, data}` that goes into the log line of the prompt, so one is never there without the other.
  final Map<String, Object?>? record;

  /// False: it waits until a turn runs.
  final bool startsTurn;

  /// Whether a running turn may take it. False behind a queued command.
  var joins = false;

  /// What the extension that opened the session tells the model after this first prompt.
  Steering? message;

  _Prompt(
    this.text, {
    this.label,
    this.from,
    this.session,
    this.notes = const [],
    this.request,
    this.received = false,
    this.record,
    this.startsTurn = true,
  });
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
