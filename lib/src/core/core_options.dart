import 'dart:io';

import 'confine.dart';

/// How den was started: the flags, the directories and the environment.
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

  /// Names of extensions that do not load in this run, such as `web`. The settings can turn off more.
  final Set<String> disabled;

  /// True when someone drives the session, and den goes on after a turn; false for `den -p`.
  /// Extensions get it in `session_start`, so one can work in the background between turns.
  final bool interactive;

  /// Whether the client can show a form, apart from [interactive]: an editor may lack them. It stays the same while den
  /// runs, because extensions offer their tools by it, and a change of the tools costs the prompt cache.
  final bool forms;

  /// Whether it can also show one in the background, while the user goes on. It needs [forms].
  final bool backgroundForms;

  /// True when den owns the terminal (the TUI). Default: [interactive]. A client without a terminal sets it to
  /// false. Extensions get it in `session_start`, so one that claims the terminal (herdr) can stay quiet.
  final bool terminal;

  /// The thinking level to start on. Null: the one of the session or of `/settings`.
  final String? level;

  /// The only tools the model gets. Null: all.
  final Set<String>? tools;

  /// The id of the session that starts this run as a subagent. Null: it is no subagent.
  final String? parent;

  /// Holds the event logs. Default: [defaultSessionDir] of [dataDir], for a subagent [subagentDir].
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
    this.forms = false,
    this.backgroundForms = false,
    bool? terminal,
    this.level,
    this.tools,
    this.parent,
    String? sessionDir,
    Map<String, String>? env,
  }) : cwd = absolutePath(cwd),
       terminal = terminal ?? interactive,
       sessionDir = sessionDir ?? (parent == null ? defaultSessionDir(dataDir) : _subagentDir(dataDir)),
       env = env ?? Platform.environment;

  /// Where the sessions of the user are.
  static String defaultSessionDir(String dataDir) => '$dataDir${Platform.pathSeparator}sessions';

  static String _subagentDir(String dataDir) => '${defaultSessionDir(dataDir)}${Platform.pathSeparator}agents';

  /// Where the sessions of subagents are, apart from those that `--continue` and the last model come from.
  String get subagentDir => _subagentDir(dataDir);
}
