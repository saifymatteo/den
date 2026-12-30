import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

/// The bundled extensions that are off by default.
const optionalExtensions = ['agents', 'herdr', 'hindsight', 'session-rename', 'web'];

/// Deletes [dir]. On Windows a child process that just ended can still hold a file for a moment, so a failed
/// delete runs again for about 5 s; then its error counts.
Future<void> deleteTemp(Directory dir) async {
  for (var retries = 50; ; retries--) {
    try {
      dir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      if (retries == 0) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Runs git in [dir] as a test user and returns its output. In a git hook or `git rebase --exec`, git sets variables
/// such as `GIT_DIR` that point to the real repository, so no `GIT_*` variable of [inherited] reaches it.
String runGit(String dir, List<String> args, {Map<String, String>? inherited}) {
  final environment = {...inherited ?? Platform.environment}
    ..removeWhere((name, _) => name.toUpperCase().startsWith('GIT_'));
  final result = Process.runSync(
    'git',
    [
      for (final setting in [
        'user.name=t',
        'user.email=t@example.com',
        'commit.gpgsign=false',
        'core.autocrlf=false',
      ]) ...['-c', setting],
      ...args,
    ],
    workingDirectory: dir,
    environment: environment,
    includeParentEnvironment: false,
  );
  if (result.exitCode != 0) throw StateError('git ${args.join(' ')}: ${result.stderr}');
  return '${result.stdout}';
}

/// A temporary den setup: data dir, working dir and an echo script.
class Harness {
  final Directory root;
  Harness._(this.root);

  static Harness create() {
    final root = Directory.systemTemp.createTempSync('den_test_');
    addTearDown(() => deleteTemp(root));
    Directory('${root.path}/data').createSync();
    Directory('${root.path}/work').createSync();
    return Harness._(root);
  }

  String get dataDir => '${root.path}/data';
  String get workDir => '${root.path}/work';
  String get scriptPath => '${root.path}/script.json';

  /// Writes the replies the echo provider plays back, one per model call.
  void script(List<Map<String, Object?>> replies) => File(scriptPath).writeAsStringSync(jsonEncode(replies));

  /// Writes a file in the working directory.
  void file(String name, String content) => File('$workDir/$name').writeAsStringSync(content);

  /// Writes an extra extension and returns its directory.
  String extension(String name, String source, {List<String> capabilities = const []}) {
    final dir = Directory('${root.path}/ext/$name')..createSync(recursive: true);
    File('${dir.path}/extension.json').writeAsStringSync(jsonEncode({'name': name, 'capabilities': capabilities}));
    File('${dir.path}/init.lua').writeAsStringSync(source);
    return dir.path;
  }

  /// Extra variables for den.env, on top of DEN_ECHO_SCRIPT.
  final vars = <String, String>{};

  /// TMPDIR keeps extension temp files inside the test root; on Windows the
  /// harness env has no TEMP, and the `/tmp` fallback does not exist.
  /// DEN_CLAUDE_BIN points to no file, so a model list never starts a real `claude`.
  Map<String, String> get env => {
    'DEN_ECHO_SCRIPT': scriptPath,
    'TMPDIR': root.path,
    'DEN_CLAUDE_BIN': '${root.path}/no-claude',
    ...vars,
  };

  /// Turns on the extensions that are off by default, unless the data dir has
  /// settings. [core] does it itself; [cli] runs with the defaults of a new user.
  /// `session-rename` stays off: it would start a den in each interactive test.
  void enableOptional([String? dataDir]) {
    final settings = File('${dataDir ?? this.dataDir}/settings.json');
    if (settings.existsSync()) return;
    settings
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'enabled': optionalExtensions.where((e) => e != 'session-rename').toList()}));
  }

  /// Runs the CLI in process and returns (exit code, stdout, stderr).
  /// [answer] is the answer to every question; null: there is no terminal.
  Future<(int, String, String)> cli(List<String> args, {bool? answer}) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runCli(
      ['--data-dir', dataDir, '--cwd', workDir, ...args],
      env: env,
      out: out,
      err: err,
      confirm: (_) => answer,
    );
    return (code, out.toString(), err.toString());
  }

  /// Starts a core with the echo provider. [env] adds to [Harness.env];
  /// [cwd] replaces [workDir]. A null [provider] lets den pick one. [disabled] bundled extensions do not load;
  /// the others are on, also those that are off by default, unless the test wrote its own settings.
  /// Each message of the core must fit the client protocol.
  Future<Core> core({
    String? cwd,
    List<String> extensions = const [],
    String? provider = 'echo',
    Map<String, String> env = const {},
    String? resume,
    Set<String> disabled = const {},
    bool interactive = false,
    String? dataDir,
  }) async {
    enableOptional(dataDir);
    final core = await Core.start(
      CoreOptions(
        dataDir: dataDir ?? this.dataDir,
        cwd: cwd ?? workDir,
        provider: provider,
        resume: resume,
        extensionDirs: extensions,
        disabled: disabled,
        interactive: interactive,
        env: {...this.env, ...env},
      ),
    );
    addTearDown(core.close);
    core.messages.listen((m) => expect(coreMessageProblem(m), isNull, reason: 'the client protocol'));
    return core;
  }

  /// The single session log in the data dir.
  File get logFile => Directory('$dataDir/sessions').listSync().whereType<File>().single;

  List<Map<String, Object?>> get entries => [
    for (final line in logFile.readAsLinesSync()) jsonDecode(line) as Map<String, Object?>,
  ];
}
