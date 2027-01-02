import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'bundled.g.dart' show testRunner;
import 'core/collection.dart';
import 'core/confine.dart';
import 'core/core.dart';
import 'core/core_options.dart';
import 'core/extension_set.dart';
import 'core/extensions.dart';
import 'core/forms.dart' show FormClose;
import 'core/hooks.dart';
import 'core/modules.dart';
import 'core/session_views.dart' show noContext;
import 'core/settings.dart';
import 'lua/host.dart';

const _defaultTimeout = 30000;

/// Time that work of a test which goes on gets at its end.
const _closeLimit = Duration(seconds: 2);

/// `den test`: runs each `test/**/*_test.lua` of the extension in [dir], or of each extension of the collection in
/// [dir]. A test runs in a Lua state of its own (`lua/test.lua`) beside a core that has only this extension and
/// `echo`, with directories and an environment made for this test. Returns 1 when a test fails or there is none.
Future<int> testExtensions(String dir, {required StringSink out, required StringSink err}) async {
  var (passed, failed) = (0, 0);

  void fail(String name, String problem) {
    failed++;
    out.writeln('  FAIL  $name');
    for (final line in problem.trimRight().split('\n')) {
      out.writeln('        $line');
    }
  }

  Future<void> runFile(_Runner runner) async {
    out.writeln('${runner.source.manifest.name}/${runner.file.replaceAll('.', '/')}.lua');
    final List<_Test> found;
    try {
      found = await runner.find();
    } catch (e) {
      return fail('the file does not load', '$e');
    }
    for (final test in found) {
      final problem = await runner.run(test);
      if (problem != null) {
        fail('${test.name} (${test.place})', problem);
      } else {
        passed++;
        out.writeln('  ok    ${test.name}');
      }
    }
  }

  final runners = <_Runner>[];
  try {
    final root = absolutePath(dir);
    for (final path in Collection.at(root)?.paths ?? [root]) {
      final source = ExtensionSource.fromDir(path);
      final tests = readTests(path);
      for (final file in tests.keys.where((name) => name.endsWith('_test'))) {
        runners.add(_Runner(source, {...source.modules, ...tests}, file));
      }
    }
  } catch (e) {
    err.writeln('den: cannot read the extension in $dir: $e');
    return 1;
  }
  for (final runner in runners) {
    await runFile(runner);
  }
  if (passed + failed == 0) {
    err.writeln('den: no tests in $dir; put them into test/<name>_test.lua of the extension');
    return 1;
  }
  out.writeln('\n$passed passed, $failed failed');
  return failed == 0 ? 0 : 1;
}

/// One `test(name, options, fn)` of a file.
class _Test {
  final String name;

  /// `<file>:<line>` of its definition.
  final String place;
  final Map<String, String> files;

  /// A null value removes a variable that every test has, such as `HOME`.
  final Map<String, String?> env;
  final Map<Option, Object?> settings;
  final bool interactive;
  final bool forms;

  /// Null: the same as [interactive].
  final bool? terminal;
  final String provider;
  final Duration timeout;

  _Test._(
    this.name,
    this.place, {
    required this.files,
    required this.env,
    required this.settings,
    required this.interactive,
    required this.forms,
    required this.terminal,
    required this.provider,
    required this.timeout,
  });

  /// Throws [HostError] for an option that is unknown or has a wrong value.
  factory _Test.from(Map<String, Object?> args, Manifest manifest) {
    final options = (args['options'] as Map).cast<String, Object?>();
    const known = ['files', 'env', 'settings', 'interactive', 'terminal', 'forms', 'provider', 'timeout'];
    for (final key in options.keys) {
      if (!known.contains(key)) throw HostError('unknown option "$key" of a test; known: ${known.join(', ')}');
    }
    T value<T>(String key, String kind, T byDefault) => switch (options[key]) {
      null => byDefault,
      final T value => value,
      _ => throw HostError('the option $key must be $kind'),
    };
    Map<String, V> texts<V extends String?>(String key) {
      final table = value<Map<Object?, Object?>>(key, 'a table', const {});
      if (table.values.any((v) => v is! V)) throw HostError('the option $key must have texts as values');
      return table.cast<String, V>();
    }

    final settings = <Option, Object?>{};
    for (final MapEntry(:key, :value) in value<Map<Object?, Object?>>('settings', 'a table', const {}).entries) {
      final option = manifest.options.where((o) => o.key == key).firstOrNull;
      if (option == null) throw HostError('extension.json has no setting "$key"');
      final table = Option.emptyTableAs(option.type, value);
      if (!option.accepts(table)) throw HostError('the setting "$key" does not take ${jsonEncode(value)}');
      settings[option] = table;
    }
    return _Test._(
      args['name'] as String,
      args['place'] as String,
      files: texts('files'),
      env: texts('env'),
      settings: settings,
      interactive: value('interactive', 'true or false', false),
      forms: value('forms', 'true or false', false),
      terminal: value<bool?>('terminal', 'true or false', null),
      provider: value('provider', 'a name', 'echo'),
      timeout: Duration(milliseconds: value<num>('timeout', 'a number', _defaultTimeout).toInt()),
    );
  }
}

/// Runs the tests of one [file], a module name.
class _Runner {
  final ExtensionSource source;

  /// The modules of the extension and its test files.
  final Map<String, String> modules;
  final String file;
  _Runner(this.source, this.modules, this.file);

  /// Runs the file without a test, to learn which tests it has. den does not run then, so the file can use only what
  /// works while an extension loads.
  Future<List<_Test>> find() => _Place.use((place) async {
    final tests = <_Test>[];
    final set = await ExtensionSet.load(place.options(), skipBroken: false);
    try {
      await _load((ext, op, args) async {
        switch (op) {
          case 'test.define':
            final test = _Test.from(args, source.manifest);
            if (tests.any((t) => t.name == test.name)) throw HostError('two tests have the name "${test.name}"');
            tests.add(test);
            return null;
          case 'test.job':
            return {'file': file};
          case final op when op.startsWith('test.'):
            throw HostError('$op works only inside a test');
        }
        return set.serve(source.manifest, ext, op, args);
      });
    } finally {
      await set.close();
    }
    return tests;
  });

  /// Runs [test] of the file. Returns why it failed, or null.
  Future<String?> run(_Test test) => _Place.use((place) async {
    Core? core;
    LuaExtension? state;
    final messages = <Map<String, Object?>>[];
    String? problem;
    try {
      test.files.forEach(place.write);
      if (test.settings.isNotEmpty) {
        Settings.change(place.dataDir, (settings) {
          test.settings.forEach((option, value) => settings.setOption(source.manifest.name, option, value));
        });
      }
      final options = place.options(extension: source.dir, test: test);
      core = await Core.start(options, onMessage: messages.add).timeout(test.timeout);
      if (core.loaded.warnings.isNotEmpty) throw StateError(core.loaded.warnings.join('\n'));
      final calls = _Calls(core, place, messages);
      await _load((ext, op, args) async {
        state = ext;
        if (op == 'test.job') return {'file': file, 'name': test.name};
        // By the capabilities of the extension. A /reload replaces the loaded set.
        return calls.serves(op) ? calls.serve(op, args) : core!.loaded.serve(source.manifest, ext, op, args);
      }).timeout(test.timeout);
    } on TimeoutException {
      problem = 'no end after ${test.timeout.inMilliseconds} ms (the option "timeout" changes the limit)';
    } catch (e) {
      problem = e is StateError ? e.message : '$e';
    }
    if (problem != null) {
      await _pump();
      for (final message in messages.where((m) => m['type'] == 'error')) {
        if (!problem!.contains('${message['message']}')) problem = '$problem\nerror of den: ${message['message']}';
      }
    }
    // A test that still runs ends at its next host function.
    state?.close();
    await core?.terminate(limit: _closeLimit);
    return problem;
  });

  /// Opens a state for the file and runs it. The state closes when the file does not run to its end.
  Future<void> _load(HostHandler host) async =>
      (await LuaExtension.load(source.manifest.name, testRunner, modules, host, shared: source.shared)).close();
}

/// Lets the streams deliver what they have.
Future<void> _pump() => Future<void>.delayed(Duration.zero);

/// Serves the functions of `den.test` for one test.
class _Calls {
  final Core _core;
  final _Place _place;

  /// All that the core sent.
  final List<Map<String, Object?>> _messages;
  final _replies = <Object?>[];
  var _calls = 0;

  /// The answers that no form got yet, and the forms that got one.
  final _answers = <Map<Object?, Object?>>[];
  final _answered = <Object?>{};
  _Calls(this._core, this._place, this._messages) {
    _core.messages.where((m) => m['type'] == 'form').listen((_) => _answerForms());
  }

  late final Map<String, Future<Object?> Function(Map<String, Object?> args)> _functions = {
    'test.tool': _tool,
    'test.event': _event,
    'test.command': _command,
    'test.action': _action,
    'test.prompt': _prompt,
    'test.replies': _addReplies,
    'test.answers': _addAnswers,
    'test.messages': (args) async {
      await _pump();
      return _messages.where((m) => m['type'] == args['type']).toList();
    },
    'test.write': (args) async => _place.write(args['path'], args['content']),
    'test.read': (args) async => _place.read(args['path']),
  };

  bool serves(String op) => _functions.containsKey(op);

  Future<Object?> serve(String op, Map<String, Object?> args) => _functions[op]!(args);

  Future<Object?> _tool(Map<String, Object?> args) async {
    final tool = _core.registry.tools[args['name']];
    if (tool == null) {
      throw HostError('no tool "${args['name']}"; known: ${_core.registry.tools.keys.join(', ')}');
    }
    return _core.calls.run(tool, args['input'], 'test-${++_calls}');
  }

  Future<Object?> _event(Map<String, Object?> args) async {
    final event = Event.values.where((e) => e.id == args['name']).firstOrNull;
    if (event == null) throw HostError('unknown event "${args['name']}"');
    final data = (args['data'] as Map).cast<String, Object?>();
    final failures = <String>[];
    Future<T> send<T>(Event<T> event, T start) =>
        runHandlers(_core.registry, event, start, payload: (_) => data, onError: failures.add);
    final Object? answer;
    switch (event) {
      case Event.prompt:
        final PromptAnswer start = (text: '${data['text'] ?? ''}', notes: const [], receiver: null);
        final (:text, :notes, :receiver) = await send(Event.prompt, start);
        answer = {'text': text, 'notes': notes, 'received': receiver != null};
      case Event.beforeTurn:
        final (:system, :messages) = await send(Event.beforeTurn, noContext);
        answer = {
          if (system.isNotEmpty) 'system': [for (final part in system) part.text].join('\n\n'),
          'messages': [for (final message in messages) message.text],
        };
      case Event.toolCall:
        answer = await send<String?>(Event.toolCall, null);
      case Event.toolOutput:
        answer = await send<String>(Event.toolOutput, '${data['text'] ?? ''}');
      case Event.toolResult:
        answer = await send<Map<String, Object?>>(Event.toolResult, {'id': data['id'], ...toolResult(data)});
      case Event.deferredTools:
        answer = await send(Event.deferredTools, const <String>[]);
      case Event.beforeReply:
        final messages = await send(Event.beforeReply, const <Steering>[]);
        answer = [for (final message in messages) message.text];
      case Event.beforeCompact:
        final compaction = await send<CompactAnswer?>(Event.beforeCompact, null);
        answer = compaction == null
            ? null
            : compaction.postpone
            ? false
            : {'summary': ?compaction.summary, 'keep': ?compaction.keep};
      case Event.compact:
        answer = await send<String>(Event.compact, '${data['summary'] ?? ''}');
      default:
        await send<void>(event, null);
        answer = null;
    }
    if (failures.isNotEmpty) throw HostError(failures.join('\n'));
    return answer;
  }

  Future<Object?> _command(Map<String, Object?> args) async {
    final from = _messages.length;
    final (end, turn) = (_next('command_end'), _next('turn_end'));
    _core.send({'type': 'command', 'name': args['name'], 'args': args['args']});
    final result = await end;
    if (result['failed'] == true) throw HostError(await _errorsSince(from));
    if (result['prompted'] == true) await turn;
    return result['list'] ?? result['text'];
  }

  Future<Object?> _action(Map<String, Object?> args) async {
    final (command, key, row) = (args['command'], args['key'], args['row']);
    final next = _core.messages.firstWhere((m) => m['type'] == 'list' && m['command'] == command)..ignore();
    _core.send({'type': 'action', 'command': '$command', 'key': '$key', 'row': '$row'});
    final answer = await next;
    if (answer['problem'] case final String problem) throw HostError(problem);
    return {'text': ?answer['text'], 'list': answer['list']};
  }

  Future<Object?> _prompt(Map<String, Object?> args) async {
    await _pump(); // An error from before the prompt is not one of its turn.
    final from = _messages.length;
    final next = _next('turn_end');
    _core.send({'type': 'prompt', 'text': args['text']});
    final end = await next;
    // A failed handler does not fail the turn: den shows an error and goes on. `stop` handlers run after the turn.
    final errors = await _errorsSince(from, until: end);
    if (errors.isNotEmpty) throw HostError(errors);
    return end['text'];
  }

  Future<Object?> _addReplies(Map<String, Object?> args) async {
    final replies = args['replies'];
    if (replies is! List) throw HostError('test.replies: expected a list of replies');
    _place.script.writeAsStringSync(jsonEncode(_replies..addAll(replies)));
    return null;
  }

  Future<Object?> _addAnswers(Map<String, Object?> args) async {
    final answers = args['answers'];
    if (answers is! List || answers.any((a) => a is! Map)) throw HostError('test.answers: expected a list of answers');
    _answers.addAll(answers.cast());
    await _pump();
    _answerForms();
    return null;
  }

  /// Gives each open form the next answer.
  void _answerForms() {
    for (final form in _core.info['forms'] as List) {
      final id = (form as Map)['id'];
      if (_answers.isEmpty || !_answered.add(id)) continue;
      final answer = _answers.removeAt(0).cast<String, Object?>();
      _core.send(
        answer['reason'] == FormClose.cancelled.name
            ? {'type': 'cancel'}
            : {'type': 'form_answer', 'action': 'submit', ...answer, 'id': id},
      );
    }
  }

  /// The next message of [type]. It can come never: then nobody waits for it.
  Future<Map<String, Object?>> _next(String type) => _core.messages.firstWhere((m) => m['type'] == type)..ignore();

  /// The errors after the first [from] messages, up to the message [until] if given.
  Future<String> _errorsSince(int from, {Map<String, Object?>? until}) async {
    await _pump();
    return [
      for (final m in _messages.skip(from).takeWhile((m) => !identical(m, until)))
        if (m['type'] == 'error') m['message'],
    ].join('\n');
  }
}

/// The directories and the environment of one test.
class _Place {
  final Directory _root;
  _Place._(this._root) {
    for (final dir in [_home, _work, _temp, dataDir]) {
      Directory(dir).createSync(recursive: true);
    }
    script.writeAsStringSync('[]');
  }

  /// Runs [work] in a new place and deletes it.
  static Future<T> use<T>(Future<T> Function(_Place place) work) async {
    // The real path, so that den.cwd() is the one that a program or a confined path shows.
    final created = Directory.systemTemp.createTempSync('den-test-').resolveSymbolicLinksSync();
    final place = _Place._(Directory(created));
    try {
      return await work(place);
    } finally {
      await place._delete();
    }
  }

  String _in(String name) => '${_root.path}${Platform.pathSeparator}$name';
  String get _home => _in('home');
  String get _work => _in('work');
  String get _temp => _in('tmp');
  String get dataDir => '$_home${Platform.pathSeparator}.den';

  /// The replies of the `echo` provider.
  File get script => File(_in('replies.json'));

  /// How a core starts here. [extension] is the directory of the one that [test] tests.
  CoreOptions options({String? extension, _Test? test}) {
    final env = <String, String?>{
      'HOME': _home,
      'USERPROFILE': _home,
      'TMPDIR': _temp,
      'DEN_ECHO_SCRIPT': script.path,
      ...?test?.env,
    };
    return CoreOptions(
      dataDir: dataDir,
      cwd: _work,
      provider: test?.provider,
      extensionDirs: [?extension],
      disabled: {
        for (final source in ExtensionSource.bundled())
          if (source.manifest.name != 'echo') source.manifest.name,
      },
      interactive: test?.interactive ?? false,
      forms: test?.forms ?? false,
      backgroundForms: test?.forms ?? false,
      terminal: test?.terminal,
      env: {for (final MapEntry(:key, :value) in env.entries) key: ?value},
    );
  }

  /// The file [path] names: from the working directory, or from the home directory with `~/`.
  File _file(Object? path) {
    if (path is! String) throw HostError('a path must be a string');
    final full = path.startsWith('~/') ? '$_home/${path.substring(2)}' : resolvePath(path, _work);
    final real = confine(full, _root.path);
    return real == null ? throw HostError('$path is outside the directories of the test') : File(real);
  }

  void write(Object? path, Object? content) {
    if (content is! String) throw HostError('test.write: the content must be a string');
    _file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  String? read(Object? path) {
    final file = _file(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  /// On Windows, something can hold a file for a moment longer. A rest in the temp directory fails no test.
  Future<void> _delete() async {
    for (var retries = 20; retries > 0; retries--) {
      try {
        return _root.deleteSync(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}
