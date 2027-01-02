import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:nocterm/nocterm.dart' show runApp, shutdownApp;

import 'acp/server.dart';
import 'core/commands.dart' show splitCommand;
import 'core/confine.dart' show homeOf;
import 'core/control_characters.dart' show oneLine;
import 'core/core.dart';
import 'core/core_options.dart';
import 'core/event_log.dart';
import 'core/proc.dart' show resumeTokenVariable;
import 'extension_commands.dart';
import 'extension_tests.dart';
import 'list_text.dart';
import 'moved.dart';
import 'new_extension.dart';
import 'release_notes.dart';
import 'signals.dart';
import 'tui/backend.dart';
import 'tui/keymap.dart';
import 'tui/link.dart' show opensLinks;
import 'tui/terminal_images.dart';
import 'tui/theme.dart';
import 'tui/program_status.dart';
import 'tui/prompt_draft.dart';
import 'tui/prompt_history.dart';
import 'tui/tui.dart';
import 'update.dart';

final _parser = ArgParser()
  ..addOption('print', abbr: 'p', help: 'Run one prompt headless and print the final answer.')
  ..addOption(
    'provider',
    help: 'Provider extension to use. Default: the last one used.',
    defaultsTo: Platform.environment['DEN_PROVIDER'],
  )
  ..addOption('model', help: 'Model for the provider.', defaultsTo: Platform.environment['DEN_MODEL'])
  ..addOption('level', help: 'Thinking level to start on.', allowed: thinkingLevels)
  ..addOption('tools', help: 'The only tools the model gets, separated by commas. Default: all.')
  ..addOption('cwd', help: 'Working directory of the session.')
  ..addOption('data-dir', help: 'Where den keeps sessions. Default: ~/.den')
  ..addOption(
    'session-dir',
    help: 'The directory for the session files of this run. Default: sessions in the data dir.',
  )
  ..addOption(
    'parent',
    help: 'With -p: the id of the session that starts this run as a subagent. /resume lists it under that session.',
  )
  ..addOption('resume', abbr: 'r', help: 'Continue the session with this id or log file.')
  ..addFlag(
    'continue',
    abbr: 'c',
    negatable: false,
    help: 'Continue the session of the working directory that was used last.',
  )
  ..addFlag('meter', negatable: false, help: 'With -p: print the final meter to stderr.')
  ..addMultiOption(
    'extension',
    abbr: 'e',
    help: 'Load an extra extension from this directory. It replaces a bundled one of the same name.',
  )
  ..addMultiOption('disable', help: 'Do not load this extension in this run.')
  ..addFlag('version', negatable: false, help: 'Print the version of den.')
  ..addFlag('help', abbr: 'h', negatable: false)
  ..addCommand('acp')
  ..addCommand('list')
  ..addCommand('install', ArgParser()..addFlag('yes', abbr: 'y', negatable: false))
  ..addCommand('remove')
  ..addCommand('new')
  ..addCommand('test')
  ..addCommand(
    'update',
    ArgParser()
      ..addFlag('extensions', negatable: false)
      ..addFlag('all', negatable: false)
      ..addFlag('yes', abbr: 'y', negatable: false),
  );

const _usage = '''
Usage: den [-p "<prompt>"] [--provider <name>]
       den acp                   Let an editor drive den, over stdin and stdout (ACP).
                                 The editor starts this command.
       den list                  Show the extensions: bundled and installed.
       den install <source>      Add an extension: a directory, or a git repository
                                 such as git:github.com/user/repo@v1.
       den install <source> <name>...
                                 Add only these extensions of a collection.
       den remove <name>         Remove an installed extension.
       den new <name>            Make a new extension in the directory <name>, with
                                 a tool, a test and types for your editor.
       den test <directory>      Run the tests of an extension, or of all in a
                                 collection: test/<name>_test.lua.
       den update                Update den itself.
       den update --extensions   Update the installed extensions.
       den update <name>         Update one installed extension, with the others of its collection.
       den update --all          Update den and the installed extensions.
install and update ask before they give an extension access; --yes agrees.
''';

/// Runs den with [args]. Returns the exit code. In tests, [watchSignal] stands in for the signals of the system, and
/// [input] for stdin.
Future<int> runCli(
  List<String> args, {
  Map<String, String>? env,
  StringSink? out,
  StringSink? err,
  Stream<List<int>>? input,
  Confirm confirm = confirmOnTerminal,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watchSignal,
}) async {
  out ??= stdout;
  err ??= stderr;
  final ArgResults opts;
  try {
    opts = _parser.parse(args);
  } on FormatException catch (e) {
    err.writeln('den: ${e.message}\n${_parser.usage}');
    return 64;
  }
  if (opts.flag('help')) {
    out.writeln('$_usage\n${_parser.usage}');
    return 0;
  }
  if (opts.flag('version')) {
    out.writeln('den ${installedVersion(installedRoot()) ?? '(not packaged)'}');
    return 0;
  }
  final dataDir = opts.option('data-dir') ?? _defaultDataDir(env ?? Platform.environment);
  final isAcp = opts.command?.name == 'acp';
  if (opts.command case final command? when !isAcp) {
    final cwd = opts.option('cwd') ?? Directory.current.path;
    return _runCommand(
      command,
      dataDir,
      cwd,
      home: homeOf(env ?? Platform.environment),
      out: out,
      err: err,
      confirm: confirm,
    );
  }
  const notForAcp = ['print', 'cwd', 'parent', 'resume', 'continue', 'meter'];
  if (isAcp && (opts.command!.rest.isNotEmpty || notForAcp.any(opts.wasParsed))) {
    err.writeln('den: "den acp" takes no text and none of --${notForAcp.join(', --')}');
    return 64;
  }
  if (opts.rest.isNotEmpty) {
    err.writeln('den: unknown command: ${opts.rest.join(' ')}');
    return 64;
  }
  final prompt = opts.option('print');

  final cwd = opts.option('cwd') ?? Directory.current.path;
  var resume = opts.option('resume');
  final parent = opts.option('parent');
  if (parent != null && (prompt == null || resume != null || opts.flag('continue'))) {
    err.writeln('den: --parent needs --print, and no --resume or --continue');
    return 64;
  }
  if (opts.flag('continue')) {
    if (resume != null) {
      err.writeln('den: use --resume or --continue, not both');
      return 64;
    }
    resume = EventLog.latest(opts.option('session-dir') ?? CoreOptions.defaultSessionDir(dataDir), cwd);
    if (resume == null) {
      err.writeln('den: no session to continue in $cwd');
      return 1;
    }
  }

  final disabled = {...opts.multiOption('disable')};
  final extraDirs = opts.multiOption('extension');
  final vars = env ?? Platform.environment;
  final otherDataDir = dataDir == _defaultDataDir(vars) ? null : dataDir;
  Future<Core> startCore(String cwd, {void Function(Map<String, Object?>)? onMessage}) => Core.start(
    CoreOptions(
      dataDir: dataDir,
      cwd: cwd,
      provider: opts.option('provider'),
      resume: resume,
      model: opts.option('model'),
      level: opts.option('level'),
      tools: opts.option('tools')?.split(',').map((t) => t.trim()).toSet(),
      sessionDir: opts.option('session-dir'),
      parent: parent,
      extensionDirs: extraDirs,
      disabled: disabled,
      interactive: prompt == null,
      terminal: prompt == null && !isAcp,
      forms: prompt == null && !isAcp,
      backgroundForms: prompt == null && !isAcp,
      env: env,
    ),
    onMessage: onMessage,
  );
  final List<String> moved;
  final Core core;
  try {
    moved = findMoved(dataDir, home: homeOf(vars), disabled: disabled, extraDirs: extraDirs);
    if (isAcp) {
      if (moved.isNotEmpty) err.writeln('den: ${movedLine(moved, dataDir: otherDataDir)}');
      return await serveAcp(
        input: input ?? stdin,
        out: out,
        err: err,
        version: installedVersion(installedRoot()) ?? 'dev',
        startCore: startCore,
        watchSignal: watchSignal,
      );
    }
    core = await startCore(cwd);
  } on StateError catch (e) {
    err.writeln('den: ${e.message}');
    return 1;
  } catch (e) {
    err.writeln('den: $e');
    return 1;
  }
  if (prompt == null) {
    return _survivingHangup(core, () {
      final notes = ReleaseNotes.open(
        dataDir,
        installedRoot(),
        home: homeOf(vars),
        disabled: disabled,
        extraDirs: extraDirs,
      );
      if (moved.isNotEmpty) notes.news.add(movedNews(moved, dataDir: otherDataDir));
      return _tui(
        core,
        PromptHistory.open(dataDir, cwd),
        PromptDraft.open(dataDir, cwd),
        Keymap.open(dataDir),
        Themes.open(dataDir),
        notes,
        homeOf(vars),
        resumed: resume != null,
        resumeToken: vars[resumeTokenVariable],
        resumeCommand: (id) =>
            resumeCommand(id, dataDir: otherDataDir, extensions: extraDirs, disabled: opts.multiOption('disable')),
      );
    });
  }
  if (moved.isNotEmpty) err.writeln('den: ${movedLine(moved, dataDir: otherDataDir)}');
  return _headless(core, prompt, out, err, showMeter: opts.flag('meter'), watchSignal: watchSignal);
}

/// Runs `den list`, `install`, `remove`, `new`, `test` or `update`.
Future<int> _runCommand(
  ArgResults command,
  String dataDir,
  String cwd, {
  required String? home,
  required StringSink out,
  required StringSink err,
  required Confirm confirm,
}) async {
  bool flag(String name) => command.options.contains(name) && command.flag(name);
  final extensions = ExtensionCommands(
    dataDir,
    home: home,
    out: out,
    err: err,
    confirm: flag('yes') ? (_) => true : confirm,
  );
  switch ((command.name, command.rest)) {
    case ('list', []):
      return extensions.list();
    case ('install', [final source, ...final names]):
      return extensions.install(source, names);
    case ('remove', [final name]):
      return extensions.remove(name);
    case ('new', [final name]):
      return newExtension(name, cwd, out: out, err: err);
    case ('test', [final dir]):
      return testExtensions(dir, out: out, err: err);
    case ('update', [final name]) when !flag('extensions') && !flag('all'):
      return extensions.update(name);
    case ('update', []) when flag('all'):
      final self = await update(installedRoot(), out: out, err: err);
      final others = await extensions.update();
      return self != 0 ? self : others;
    case ('update', []) when flag('extensions'):
      return extensions.update();
    case ('update', []):
      return update(installedRoot(), out: out, err: err);
  }
  err.writeln('den: wrong use of "den ${command.name}"\n$_usage');
  return 64;
}

/// The command that reopens session [id] in its working directory. The
/// terminal runs it without den's environment, so it names a [dataDir] other
/// than the default. It repeats the extension flags: a resumed session must
/// not run with other extensions than it had. The model is in the event log.
List<String> resumeCommand(
  String id, {
  String? dataDir,
  List<String> extensions = const [],
  List<String> disabled = const [],
}) => [
  'den',
  if (dataDir != null) ...['--data-dir', Directory(dataDir).absolute.path],
  for (final dir in extensions) ...['-e', Directory(dir).absolute.path],
  for (final name in disabled) ...['--disable', name],
  '-r',
  id,
];

/// Closes [core] after a signal, then leaves the terminal and the process.
void _terminateTui(Core core) => core.terminate().whenComplete(shutdownApp);

/// Runs [tui], and closes [core] when the terminal is gone.
Future<int> _survivingHangup(Core core, Future<int> Function() tui) {
  final code = Completer<int>();
  survivingClosedOutput(() => code.complete(tui()), onGone: () => _terminateTui(core));
  return code.future;
}

/// Terminal client: runs [DenTui] until the user quits, then closes [core].
/// [home] shows as `~` in the sidebar. [resumeToken] and [resumeCommand] go
/// to [ProgramStatus].
Future<int> _tui(
  Core core,
  PromptHistory history,
  PromptDraft draft,
  Keymap keymap,
  Themes themes,
  ReleaseNotes releaseNotes,
  String? home, {
  required bool resumed,
  required String? resumeToken,
  required List<String> Function(String id) resumeCommand,
}) async {
  final session = await _ask(core, 'session');
  // A new session starts with an empty screen: its first entries are only those of the start.
  if (!resumed) session.remove('transcript');
  final images = TerminalImages();
  final backend = DenBackend(null, null, images);
  final status = ProgramStatus(
    write: backend.writeRaw,
    info: session,
    resumeCommand: resumeCommand,
    pid: pid,
    token: resumeToken,
  );
  final reports = core.messages.listen(status.received);
  void send(Map<String, Object?> message) {
    status.sent(message);
    core.send(message);
  }

  Future<void>? closing;
  Future<void> close() => closing ??= core.close();
  // shutdownApp exits the process, so the core closes before it.
  void quit() => close().whenComplete(shutdownApp);
  // The backend takes SIGINT as Ctrl+C.
  final signals = onEndSignal((_) {
    draft.save();
    return _terminateTui(core);
  }, interrupt: false);
  await runApp(
    DenTui(
      messages: core.messages,
      send: send,
      info: session,
      onQuit: () {
        status.quit();
        quit();
      },
      history: history,
      draft: draft,
      keymap: keymap,
      themes: themes,
      releaseNotes: releaseNotes,
      home: home,
      version: installedVersion(installedRoot()),
      opensLinks: opensLinks(Platform.environment),
      images: images,
    ),
    enableHotReload: false,
    backend: backend,
  );
  for (final signal in signals) {
    await signal.cancel();
  }
  await reports.cancel();
  await close();
  return 0;
}

/// Headless client: sends one prompt, prints errors to [err] and the final
/// answer to [out]. With [showMeter], prints the last meter to [err]. Returns 1 when
/// the turn or the command failed; another error, as of a handler, is only printed.
/// A signal ends it without an answer.
Future<int> _headless(
  Core core,
  String prompt,
  StringSink out,
  StringSink err, {
  bool showMeter = false,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watchSignal,
}) async {
  ProcessSignal? endedBy;
  final terminated = Completer<void>();
  final signals = onEndSignal(
    (signal) {
      if (endedBy != null) return;
      endedBy = signal;
      terminated.complete(core.terminate());
    },
    interrupt: true,
    watch: watchSignal,
  );

  for (final warning in (await _ask(core, 'session'))['warnings'] as List) {
    err.writeln('den: warning: $warning');
  }
  final commands = await _commands(core, prompt);
  var failed = false;
  String? answer;
  Map<String, Object?>? meter;
  final statuses = <String, String>{};
  final done = core.messages.firstWhere((m) {
    switch (m['type']) {
      case 'status':
        final id = m['id'] as String;
        final text = m['text'] as String?;
        if (text == null) {
          statuses.remove(id);
        } else if (statuses[id] != text) {
          statuses[id] = text;
          err.writeln('den: $id: $text');
        }
      case 'meter':
        meter = m;
      case 'shown_image':
        final (text, path) = (m['text'], oneLine('${m['path']}'));
        err.writeln('den: image: ${text == path ? path : '$text: $path'}');
      case 'error':
        err.writeln('den: ${m['message']}');
      case 'turn_end':
        answer = m['text'] as String?;
        return true;
      case 'command_end':
        failed = m['failed'] == true;
        if (m['prompted'] == true) break; // The answer is that of the turn the command started.
        final list = m['list'];
        answer = list is Map ? listText(list) : (m['text'] as String?) ?? '';
        return true;
    }
    return false;
  });
  var isCommand = false;
  final command = splitCommand(prompt);
  if (command != null && commands.contains(command.name)) {
    isCommand = true;
    core.send({'type': 'command', 'name': command.name, 'args': command.rest?.trim() ?? ''});
  } else {
    core.send({'type': 'prompt', 'text': prompt});
  }
  await Future.any([done, terminated.future]);
  await core.close();
  for (final signal in signals) {
    await signal.cancel();
  }
  // As a shell reports a program that a signal ended.
  if (endedBy case final signal?) return 128 + signal.signalNumber;
  if (answer != null && (answer!.isNotEmpty || !isCommand)) out.writeln(answer);
  if (showMeter && meter != null) err.writeln('meter: ${meter!['used']} / ${meter!['limit']} tokens');
  return failed || answer == null ? 1 : 0;
}

/// Sends the client message [type], which asks for the core message of the same type, and returns that.
Future<Map<String, Object?>> _ask(Core core, String type) {
  final answer = core.messages.firstWhere((m) => m['type'] == type);
  core.send({'type': type});
  return answer;
}

/// The command names the core knows; none when [prompt] does not start with `/`.
Future<Set<Object?>> _commands(Core core, String prompt) async {
  if (!prompt.startsWith('/')) return const {};
  final answer = await _ask(core, 'commands');
  return {for (final command in answer['commands'] as List) (command as Map)['name']};
}

String _defaultDataDir(Map<String, String> env) {
  return '${homeOf(env) ?? '.'}${Platform.pathSeparator}.den';
}
