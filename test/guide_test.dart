import 'dart:convert';
import 'dart:io';

import 'package:den/src/bundled.g.dart';
import 'package:den/src/core/extensions.dart' show ExtensionSource, Manifest, capabilityMeaning;
import 'package:den/src/core/hooks.dart' show Event;
import 'package:den/src/core/host_functions.dart' show hostFunctions;
import 'package:den/src/core/proc.dart' show which;
import 'package:den/src/new_extension.dart' show typeFiles;
import 'package:image/image.dart' as img;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'den_test_test.dart' show denTest;
import 'modules_test.dart' show modules, run;
import 'reload_test.dart' show reload;
import 'support/harness.dart';

/// The guide for extension authors, with LF line ends also on Windows.
final guide = File('docs/extensions.md').readAsStringSync().replaceAll('\r\n', '\n');

/// The types of `den` and of `den.test`.
final types = editorTypes['den.lua']!;
final testTypes = editorTypes['den/test.lua']!;

typedef Block = ({String language, String text, String? path});

/// The code blocks of [guide]. `path` is the file that the line before the block names, such as `shout/init.lua`.
final blocks = [
  for (final match in RegExp(r'([^\n]*)\n\n( *)```(\w+)\n(.*?)\n *```', dotAll: true).allMatches(guide))
    (
      language: match[3]!,
      text: '${match[4]!.split('\n').map((line) => line.replaceFirst(match[2]!, '')).join('\n')}\n',
      path: RegExp(r'`([\w-]+/[\w./-]+\.(?:lua|json))`').allMatches(match[1]!).lastOrNull?[1],
    ),
];

/// The files of all examples, by path. A later Lua block for the same file goes to its end.
Map<String, String> examples() {
  final files = <String, String>{};
  for (final (:language, :text, :path) in blocks) {
    if (language != 'lua' && language != 'json') continue;
    if (path == null) fail('the line before this block names no file:\n$text');
    if (language == 'json') expect(files, isNot(contains(path)));
    files[path] = '${files[path] ?? ''}$text';
  }
  return files;
}

/// Writes the examples into the directory of [h] and returns the path of it.
String write(Harness h) {
  final root = '${h.root.path}/guide';
  modules(root, examples());
  return root;
}

/// The first group of each match of [pattern] in [text].
Set<String> all(String pattern, String text) => {
  for (final match in RegExp(pattern, multiLine: true).allMatches(text)) match[1]!,
};

/// The names in the second column of the row of [event] in the table of events: its data.
Set<String> documentedData(Event<Object?> event) => all(
  r'`(\w+)`',
  RegExp('^\\| `${event.id}` \\|[^|]*\\|([^|]*)\\|\$', multiLine: true).firstMatch(_section('Events'))![1]!,
);

/// The fields of the class [name] in [types].
Set<String> typedFields(String name) {
  final fields = RegExp('^---@class ${RegExp.escape(name)}\\n((?:---@field .*\\n)*)', multiLine: true);
  return all(r'^---@field (\w+)', fields.firstMatch(types)![1]!);
}

/// Every function in the table `den` of an extension, such as `den.fs.read`.
Future<Set<String>> denFunctions() async {
  final h = Harness.create();
  final ext = h.extension('names', '''
    local names = {}
    local function walk(path, value)
      local meta = getmetatable(value)
      if type(value) == "function" or type(meta) == "table" and meta.__call then names[#names + 1] = path end
      if type(value) == "table" then
        for key, item in pairs(value) do walk(path .. "." .. key, item) end
      end
    end
    walk("den", den)
    den.command("names", function() return den.json.encode(names) end)
  ''');
  return {
    ...(jsonDecode('${await run(await h.core(extensions: [ext]), 'names')}') as List).cast<String>(),
  };
}

void main() {
  group('the examples of the guide', () {
    test('pass their tests', () async {
      final h = Harness.create();
      final root = write(h);
      final extensions = [
        for (final path in examples().keys)
          if (path.endsWith('/extension.json')) File('$root/$path').parent,
      ];
      expect(extensions, isNotEmpty);
      for (final dir in extensions) {
        // The tests that the guide does not show.
        final more = File('test/guide/${dir.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}_test.lua');
        if (more.existsSync()) modules(dir.path, {'test/more_test.lua': more.readAsStringSync()});
        final (code, out, err) = await denTest(dir.path);
        expect(code, 0, reason: '${dir.path}\n$out$err');
      }
      final (code, out, _) = await denTest('$root/tools');
      expect(code, 0);
      expect(out, allOf(contains('loud/test/'), contains('quiet/test/')));
    });

    test('give the output that the guide shows', () async {
      final (_, out, _) = await denTest('${write(Harness.create())}/shout');
      expect(out, blocks.singleWhere((b) => b.language == 'text').text);
    });

    test('have a key that works', () async {
      final h = Harness.create();
      final core = await h.core(extensions: ['${write(h)}/greet']);
      final inserted = core.messages.firstWhere((m) => m['type'] == 'insert');
      core.send({'type': 'key', 'key': 'alt+d'});
      expect((await inserted)['text'], matches(r'^\d{4}-\d\d-\d\d$'));
    });
  });

  group('the guide and the types have', () {
    test('every function of den, and no other', () async {
      final functions = await denFunctions();
      expect(functions, containsAll(['den.tool', 'den.http', 'den.http.open', 'den.json.encode']));
      expect(all(r'^\| `(den\.[\w.]+)\(', guide), functions, reason: 'the table of functions in the guide');
      expect(all(r'^function (den\.[\w.]+)\(', types), functions, reason: 'lib/src/lua/types/den.lua');
      expect(functions, containsAll(all(r'\b(den\.[\w.]+)\(', guide)), reason: 'a call in the text of the guide');
    });

    test('the capability of each function, and whether it works while an extension loads', () {
      const registers = {'tool', 'command', 'key', 'on', 'provider'};
      final rows = RegExp(r'^\| `den\.([\w.]+)\(.*?\)` \| (?:`([\w.]+)`)? ?\| (yes|no) \|', multiLine: true);
      final seen = <String>{};
      for (final row in rows.allMatches(guide)) {
        final name = row[1]!;
        if (name.startsWith('json.')) continue; // Lua alone.
        final op = registers.contains(name) ? 'register' : (name == 'remove_tool' ? 'unregister' : name);
        final function = hostFunctions[op]!;
        expect((row[2], row[3] == 'yes'), (function.capability, function.worksWhileLoading), reason: 'den.$name');
        seen.add(op);
      }
      // The others are the methods of what these functions return or pass.
      expect(hostFunctions.keys.toSet().difference(seen), {
        'emit',
        'tool.output',
        'tool.run',
        ...['proc.read', 'proc.write', 'proc.close_stdin', 'proc.kill', 'proc.wait'],
        ...['http.read', 'http.close', 'http.server_close', 'http.respond', 'http.write', 'http.finish'],
      });
      expect(all(r'^\| `([\w:.]+)` \| [A-Z]', _section('Functions and capabilities')), capabilityMeaning.keys.toSet());
    });

    test('every field of den.tool', () {
      final code = RegExp(r'^function den\.tool\(spec\)\n.*?^end$', multiLine: true, dotAll: true);
      final fields = all(r'\bspec\.(\w+)', code.firstMatch(prelude)![0]!);
      expect(fields, containsAll(['name', 'run', 'words', 'subject', 'top_level', 'open']));
      expect(typedFields('den.ToolSpec'), fields);
      expect(all(r'`(\w+)(?: = [^`]*)?`', _section('Tools')), containsAll(fields));
    });

    test('every method of a process, a response and a request', () {
      for (final (object, name) in [('Proc', 'p'), ('Response', 'response'), ('Request', 'request')]) {
        final methods = all('^function $object:(\\w+)\\(', prelude);
        expect(methods, isNotEmpty);
        expect(all('^\\| `$name:(\\w+)\\(', guide), methods);
        expect(all('^function $object:(\\w+)\\(', types), methods);
      }
    });

    test('every den module with its functions', () {
      expect(all(r'^\| `(den\.\w+)` \| `', _section('Modules')), denModules.keys.toSet());
      for (final MapEntry(key: module, value: source) in denModules.entries) {
        final name = module.substring('den.'.length);
        // The module is its own type, so it needs a class, and the types of what its functions take and return.
        expect(source, contains('---@class $module\n'));
        final functions = all('^function $name\\.(\\w+)\\(', source);
        expect(functions, isNotEmpty);
        expect(all('^\\|.*\\| `$name\\.(\\w+)\\(', guide), functions, reason: module);
        expect(all('^---@return .*\\nfunction $name\\.(\\w+)\\(', source), functions, reason: '$module: ---@return');
      }
    });

    test('every function of den.test', () {
      final functions = all(r'^function test\.(\w+)\(', testRunner);
      expect(functions, contains('tool'));
      expect(all(r'^\| `test\.(\w+)\(', guide), functions);
      expect(all(r'^function test\.(\w+)\(', testTypes), functions);
    });

    test('every type of a setting', () {
      for (final type in all(r'^\| `(\w+)` \|', _section('Settings'))) {
        final json = {
          'name': 'x',
          'settings': {
            'x': {
              'type': type,
              'choices': ['a/b'],
              'default': switch (type) {
                'bool' => true,
                'number' => 1,
                'list' => ['a/b'],
                'numbers' => {'a/b': 1},
                _ => 'a/b',
              },
            },
          },
        };
        expect(() => Manifest.fromJson(json), returnsNormally, reason: type);
      }
      expect(all(r'^\| `(\w+)` \|', _section('Settings')), {
        ...['bool', 'text', 'number', 'choice', 'model', 'list', 'numbers', 'secret'],
      });
    });

    test('every event with the data that a handler gets', () async {
      final h = Harness.create()..script([]);
      File('${h.workDir}/dot.png').writeAsBytesSync(img.encodePng(img.Image(width: 2, height: 2)));
      final ids = [for (final event in Event.values) event.id];
      final watch = h.extension('watch', '''
        for _, id in ipairs({ "${ids.join('", "')}" }) do
          den.on(id, function(event) den.ui.status("seen", id .. " " .. den.json.encode(event)) end)
        end
        den.provider({ name = "talk", context_window = 1000,
          models = function() return { { id = "m", context_window = 2000 } } end,
          stream = function(request, emit)
            local last = request.messages[#request.messages]
            local text = last.content[1].text or ""
            if text == "fail" then error("no", 0) end
            if text == "look" then emit({ type = "tool_call", id = "1", name = "look" }) end
            emit({ type = "text", text = "ok" })
          end })
        ''');
      final look = h.extension(
        'look',
        '''
        den.tool({ name = "deep", run = function() return "deep" end })
        den.tool({ name = "look", run = function(_, call)
          call.output("out\\n")
          call.run("deep")
          den.deferred_tools()
          den.prompt("join") -- joins the running turn: steer
          return { content = "in", images = { den.fs.image("dot.png") } }
        end })
      ''',
        capabilities: ['fs', 'prompt', 'tools'],
      );
      final core = await h.core(extensions: [watch, look], provider: 'talk');
      final seen = <String, Set<String>>{};
      core.messages.where((m) => m['id'] == 'seen' && m['text'] != null).listen((m) {
        final [id, json] = '${m['text']}'.split(RegExp(' (?={)'));
        seen.putIfAbsent(id, () => {}).addAll((jsonDecode(json) as Map).keys.cast());
      });

      core.send({'type': 'model', 'provider': 'talk', 'model': 'm'});
      await prompt(core, 'look');
      await prompt(core, 'fail');
      await run(core, 'compact');
      final tree = core.messages.firstWhere((m) => m['type'] == 'tree');
      core.send({'type': 'tree'});
      final first = ((await tree)['nodes'] as List).cast<Map>().firstWhere((n) => n['kind'] == 'reply');
      final moved = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == 'tree');
      core.send({'type': 'tree', 'go': first['id']});
      await moved;
      await reload(core);
      await pumpEventQueue();

      for (final event in Event.values) {
        expect(documentedData(event), seen[event.id], reason: '${event.id} in the guide');
        expect(typedFields('den.event.${event.id}'), seen[event.id], reason: '${event.id} in the types');
      }
      expect(all(r'---@overload fun\(event: "(\w+)"', types), ids.toSet());
    });
  });

  test('the types in the directory of an extension are no modules of it', () {
    final h = Harness.create();
    final dir = '${write(h)}/shout';
    modules(dir, {for (final MapEntry(:key, :value) in typeFiles.entries) '.types/$key': value});
    expect(ExtensionSource.fromDir(dir).modules, isEmpty);
  });

  // Not on the machines of CI. CONTRIBUTING.md says how to run it.
  final server = which('lua-language-server', Platform.environment, windows: Platform.isWindows);
  test('the Lua language server finds the mistakes, and none in the examples', () async {
    final h = Harness.create();
    final root = write(h);
    // Each line has one mistake.
    const mistakes = '''
den.tol({})
den.tool({ nam = "x", run = function() end })
den.tool({ name = "x", run = function(_, call) call.outptu("x") end })
den.on("tool_call", function(event) return event.nam end)
den.on("lunch", function() end)
den.command("x", function() end, { argument = { nam = "x", description = "X" } })
den.provider({ name = "x", stream = function(request) return request.levle end })
den.provider({ name = "x", stream = function(_, emit) emit({ type = "txt" }) end })
den.fs.read(1)
den.proc.spawn({ cmd = "x" }):raed()
den.http.opne({ url = "x" })
require("den.paths").hoem()
require("den.test").tol("x")
io.open("x")
''';
    modules(root, {
      'mistakes.lua': mistakes,
      // At the root, because the server checks all examples at once.
      '.luarc.json': examples()['shout/.luarc.json']!,
      for (final MapEntry(:key, :value) in typeFiles.entries) '.types/$key': value,
    });
    final report = '${h.root.path}/report.json';
    final result = await Process.run(server!, [
      '--check=$root',
      '--checklevel=Warning',
      '--check_format=json',
      '--check_out_path=$report',
      '--logpath=${h.root.path}/log',
      '--metapath=${h.root.path}/meta',
    ]);
    expect(File(report).existsSync(), isTrue, reason: '${result.stdout}${result.stderr}');
    final found = <String, Set<int>>{};
    (jsonDecode(File(report).readAsStringSync()) as Map).forEach((uri, problems) {
      for (final problem in (problems as List).cast<Map>()) {
        final line = ((problem['range'] as Map)['start'] as Map)['line'] as int;
        found.putIfAbsent(Uri.parse('$uri').pathSegments.last, () => {}).add(line + 1);
      }
    });
    expect(found, {
      'mistakes.lua': {for (var line = 1; line < mistakes.split('\n').length; line++) line},
    });
  }, skip: server == null ? 'no lua-language-server on PATH' : null);
}

/// The text of the guide under the heading [title], up to the next one of the same or a higher level.
String _section(String title) {
  final start = RegExp('^(#+) ${RegExp.escape(title)}\\n', multiLine: true).firstMatch(guide)!;
  final rest = guide.substring(start.end);
  final end = RegExp('^#{1,${start[1]!.length}} ', multiLine: true).firstMatch(rest);
  return end == null ? rest : rest.substring(0, end.start);
}
