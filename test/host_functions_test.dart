import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/core/host_functions.dart' show hostFunctions;
import 'package:test/test.dart';

import 'support/harness.dart';

/// What a host function should be: the capability it needs (null: none), whether it works while an
/// extension loads, a Lua expression that uses it, and the value of that expression.
typedef Row = ({String? needs, bool loading, String lua, Object? gives});

Row row(String? needs, String lua, Object? gives, {bool loading = true}) =>
    (needs: needs, loading: loading, lua: lua, gives: gives);

/// Every host function. A new one needs a line here too.
final rows = <String, Row>{
  'register': row(null, 'den.on("stop", function() end)', null),
  'unregister': row(null, 'den.remove_tool("none")', null),
  'setting': row(null, 'den.setting("greeting")', 'hi'),
  'platform': row(null, 'den.platform()', Platform.operatingSystem),
  'executable': row(null, 'den.executable()', Platform.resolvedExecutable),
  'cwd': row(null, 'type(den.cwd())', 'string'),
  'now': row(null, 'math.type(den.now())', 'integer'),
  'date': row(null, r'den.date():match("^%d+%-%d%d%-%d%d$") ~= nil', true),
  // Outside a provider call the core answers with this error.
  'emit': row(
    null,
    'select(2, pcall(raw, "emit", { type = "text" }))',
    'emit: no provider call is running',
    loading: false,
  ),
  'task': row(null, 'in_task()', 'ran', loading: false),
  'record': row(null, 'den.record({ a = 1 })', null, loading: false),
  'name': row(null, 'den.name("a name")', true, loading: false),
  'sleep': row(null, 'den.sleep(1)', null, loading: false),
  'cancelled': row(null, 'den.cancelled()', false, loading: false),
  'tool.output': row(null, 'raw("tool.output", { id = "t", text = "out\\n" })', null, loading: false),
  'tools': row(null, 'type(den.tools()[1].name)', 'string', loading: false),
  'deferred_tools': row(null, '#den.deferred_tools("none")', 0, loading: false),
  // Outside a tool call the core answers with this error.
  'tool.run': row(
    'tools',
    'select(2, pcall(raw, "tool.run", { id = "t", calls = {} }))',
    'call.run: this tool call is over',
    loading: false,
  ),
  'ui.status': row(null, 'den.ui.status("s", "text")', null, loading: false),
  'ui.widget': row(null, 'den.ui.widget("w", { title = "W", rows = { { label = "r" } } })', null, loading: false),
  'ui.loaded': row(null, 'den.ui.loaded("skills", { "tdd" })', null, loading: false),
  'ui.list_changed': row(null, 'den.ui.list_changed("none")', null, loading: false),
  'ui.insert': row(null, 'den.ui.insert("typed")', null, loading: false),
  'ui.shows_forms': row(null, 'den.ui.shows_forms()', false),
  // This core has no client that shows forms. test/form_test.dart has one.
  'ui.form': row(
    null,
    'select(2, pcall(raw, "ui.form", {}))',
    'den.ui.form: this client cannot show forms; ask den.ui.shows_forms() first',
    loading: false,
  ),
  'ui.image': row(
    'fs',
    'select(2, pcall(raw, "ui.image", { path = "a.txt" }))',
    'den.ui.image: cannot show a.txt: it is no PNG, JPEG, GIF or WebP image',
    loading: false,
  ),
  'ui.style': row(null, 'den.ui.style({ reply = { time = false } })', null, loading: false),
  'env': row('env', 'den.env("GREETING")', 'from env'),
  'secrets': row('secrets', 'type(den.secrets())', 'table'),
  'prompt': row('prompt', 'den.prompt("hello")', null, loading: false),
  // One that works replaces the session of this test.
  'session.open': row(
    'session.open',
    'select(2, pcall(raw, "session.open", { parent = "none" }))',
    'den.session.open: no session "none"',
    loading: false,
  ),
  // This session has no prompt yet.
  'session.history': row(null, '#den.session.history()', 0, loading: false),
  'sessions.groups': row('sessions', 'den.sessions.groups()[1].open', true, loading: false),
  'sessions.trash': row(
    'sessions',
    'den.sessions.trash({ "none" }, 0).kept.none',
    'there is no such group',
    loading: false,
  ),
  'sessions.trashed': row('sessions', '#den.sessions.trashed()', 0, loading: false),
  'sessions.restore': row(
    'sessions',
    'select(2, pcall(raw, "sessions.restore", { id = "none" }))',
    'den.sessions.restore: the trash has no group "none"',
    loading: false,
  ),
  'sessions.delete': row(
    'sessions',
    'den.sessions.delete({ "none" }, 0).kept.none',
    'there is no such group',
    loading: false,
  ),
  'fs.read': row('fs', 'den.fs.read("a.txt")', 'alpha'),
  'session.read': row('fs', 'den.session.read("a.txt")', 'alpha\n'),
  'fs.write': row('fs', 'den.fs.write("new.txt", "x")', null),
  'fs.list': row('fs', 'den.fs.list("dir")[1].name', 'b.txt'),
  'fs.image': row('fs', 'den.fs.image("none.png")', null),
  'fs.temp': row('fs', 'den.fs.read(den.fs.temp("t.txt", "secret"))', 'secret'),
  'proc.spawn': row('proc', 'math.type(chat().pid)', 'integer'),
  'proc.which': row('proc', 'den.proc.which("no-such-program")', null),
  'proc.read': row('proc', 'chat():read().data', 'ready'),
  'proc.write': row('proc', 'said(chat(), "hey")', 'got hey'),
  'proc.close_stdin': row('proc', 'ended(chat()).exit', 0),
  'proc.wait': row('proc', 'ended(chat()).killed', false),
  'proc.kill': row('proc', 'chat():kill()', null),
  'http': row('http', 'den.http({ url = server().url }).body', 'served'),
  'http.open': row('http', 'den.http.open({ url = server().url }).status', 201),
  'http.read': row('http', 'den.http.open({ url = server().url }):read()', 'served'),
  'http.close': row('http', 'den.http.open({ url = server().url }):close()', null),
  'http.serve': row('http.serve', 'server().url:match("^http://127.0.0.1:") ~= nil', true),
  'http.server_close': row('http.serve', 'server():close()', null),
  'http.respond': row('http.serve', 'den.http({ url = server().url }).status', 201),
  'http.write': row('http.serve', 'den.http({ url = server().url }).body', 'served'),
  'http.finish': row('http.serve', 'finished()', true),
};

/// All but `fs:cwd`, which grants a part of `fs`.
const capabilities = [
  'env',
  'fs',
  'http',
  'http.serve',
  'proc',
  'prompt',
  'secrets',
  'session.open',
  'sessions',
  'tools',
];

/// Calls a host function as the prelude does, but by its name in the core.
const raw = '''
  local function raw(op, args)
    local reply = den.json.decode(coroutine.yield(den.json.encode({ op = op, args = args or {} })))
    if reply.error then error(reply.error, 0) end
    return reply.value
  end
''';

const helpers = '''
  local function in_task()
    local state = "waits"
    den.task(function() state = "ran" end)
    while state == "waits" do den.sleep(1) end
    return state
  end
  local function chat()
    return den.proc.spawn({ cmd = den.executable(), args = { "chat.dart" }, lines = true })
  end
  local function said(p, text)
    p:read()
    p:write(text .. "\\n")
    return p:read().data
  end
  local function ended(p) p:close_stdin() return p:wait() end
  local done
  local function server()
    return den.http.serve({ handler = function(req)
      req:respond({ status = 201 })
      req:write("served")
      req:finish()
      done = true
    end })
  end
  local function finished()
    den.http({ url = server().url })
    while not done do den.sleep(1) end
    return done
  end
''';

/// Lua that puts what each of [expressions] gives into the table `results`, by name.
String resultsOf(Map<String, String> expressions) => [
  'local results = {}',
  for (final MapEntry(key: op, value: lua) in expressions.entries)
    '''
    do
      local ok, value = pcall(function() return ($lua) end)
      if value == nil then value = den.json.null end
      results["$op"] = ok and { value = value } or { error = tostring(value) }
    end''',
].join('\n');

/// Runs the command [name], which returns a JSON object.
Future<Map<String, Object?>> run(Core core, String name) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == name);
  core.send({'type': 'command', 'name': name});
  return jsonDecode((await end)['text'] as String) as Map<String, Object?>;
}

void main() {
  test('this file tests every host function that den declares', () {
    expect(rows.keys.toSet(), hostFunctions.keys.toSet());
  });

  test('each host function serves an extension with its capability', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..file('chat.dart', r'''
        import 'dart:io';
        void main() {
          print('ready');
          for (String? l; (l = stdin.readLineSync()) != null;) {
            print('got $l');
          }
        }
      ''')
      ..script([
        {'text': 'Hello.'},
      ]);
    Directory('${h.workDir}/dir').createSync();
    h.file('dir/b.txt', 'beta');
    h.vars['GREETING'] = 'from env';
    // `none` has no capability, so it uses only what needs none.
    String extension(String name, List<String> granted, bool Function(Row) uses) {
      final lua = resultsOf({
        for (final MapEntry(key: op, value: row) in rows.entries)
          if (uses(row)) op: row.lua,
      });
      final dir = h.extension(
        name,
        '$raw $helpers den.command("$name", function() $lua return den.json.encode(results) end)',
      );
      final greeting = {'type': 'text', 'label': 'Greeting', 'default': 'hi'};
      File('$dir/extension.json').writeAsStringSync(
        jsonEncode({
          'name': name,
          'capabilities': granted,
          'settings': {'greeting': greeting},
        }),
      );
      return dir;
    }

    final core = await h.core(
      extensions: [
        extension('none', [], (row) => row.needs == null),
        extension('all', capabilities, (row) => row.needs != null),
      ],
    );
    final sent = <Object?>{};
    core.messages.listen((m) => sent.add(m['type']));
    final turn = core.messages.firstWhere((m) => m['type'] == 'turn_end');

    final results = {...await run(core, 'none'), ...await run(core, 'all')};

    expect(results, {
      for (final MapEntry(key: op, value: row) in rows.entries) op: {'value': row.gives},
    });
    await turn;
    expect(sent, containsAll(['tool_output', 'status', 'widget', 'insert', 'style', 'name', 'prompt']));
    expect(h.entries.map((e) => e['type']), contains('record'));
  });

  test('den.fs.read with max_bytes gives the start of a file, and never a part of a character', () async {
    final h = Harness.create()..file('a.txt', 'aé€𝄞b');
    File('${h.workDir}/binary').writeAsBytesSync([0x61, 0xff, 0xfe, 0x61]);
    final reads = {
      for (var most = 1; most <= 12; most++) '$most': 'den.fs.read("a.txt", { max_bytes = $most })',
      'binary': 'den.fs.read("binary", { max_bytes = 99 })',
      'zero': 'den.fs.read("a.txt", { max_bytes = 0 })',
    };
    final ext = h.extension(
      'reads',
      'den.command("reads", function() ${resultsOf(reads)} return den.json.encode(results) end)',
      capabilities: ['fs'],
    );
    final results = await run(await h.core(extensions: [ext]), 'reads');
    expect(results.remove('binary'), {'error': endsWith('den.fs.read: It is no UTF-8 text: binary')});
    expect(results.remove('zero'), {'error': endsWith('den.fs.read: max_bytes must be a whole number above 0')});
    final texts = [for (var most = 1; most <= 12; most++) (results['$most'] as Map)['value']];
    expect(texts.join(' '), 'a a aé aé aé aé€ aé€ aé€ aé€ aé€𝄞 aé€𝄞b aé€𝄞b');
  });

  test('each host function refuses an extension without its capability', () async {
    final h = Harness.create();
    final extensions = [
      for (final (i, missing) in capabilities.indexed)
        h.extension(
          'no$i',
          '''
          $raw
          den.command("no$i", function()
            ${resultsOf({for (final MapEntry(key: op, value: row) in rows.entries)
            if (row.needs == missing) op: 'raw("$op")'})}
            return den.json.encode(results)
          end)
          ''',
          capabilities: [
            for (final c in capabilities)
              if (c != missing) c,
          ],
        ),
    ];
    final core = await h.core(extensions: extensions);

    for (final (i, missing) in capabilities.indexed) {
      expect(await run(core, 'no$i'), {
        for (final MapEntry(key: op, value: row) in rows.entries)
          if (row.needs == missing) op: {'error': 'no$i: $op needs the "$missing" capability'},
      });
    }
  });

  test('fs:cwd keeps each host function with a path in the working directory', () async {
    final h = Harness.create();
    final withPath = rows.keys.where((op) => rows[op]!.needs == 'fs' && op != 'fs.temp');
    final ext = h.extension(
      'confined',
      '''
      $raw
      den.command("confined", function()
        ${resultsOf({for (final op in withPath) op: 'raw("$op", { path = "../out.txt", content = "x" })'})}
        return den.json.encode(results)
      end)
    ''',
      capabilities: ['fs:cwd'],
    );
    final core = await h.core(extensions: [ext]);

    expect(await run(core, 'confined'), {
      for (final op in withPath) op: {'error': 'den.$op: ../out.txt is outside the working directory'},
    });
  });

  test('only some host functions work while an extension loads', () async {
    final h = Harness.create();
    final ext = h.extension('early', '''
      $raw
      ${resultsOf({for (final op in rows.keys) op: 'raw("$op")'})}
      den.command("early", function() return den.json.encode(results) end)
    ''', capabilities: capabilities);
    final core = await h.core(extensions: [ext]);

    final results = await run(core, 'early');

    // Without arguments many of them fail, but not for this reason.
    final refused = {
      for (final MapEntry(key: op, value: result) in results.entries)
        if ('${(result as Map)['error']}'.contains('does not work while an extension loads')) op,
    };
    expect(refused, {
      for (final MapEntry(key: op, value: row) in rows.entries)
        if (!row.loading) op,
    });
  });

  test('a host function that den does not declare is refused, whatever the extension may use', () async {
    final h = Harness.create();
    const undeclared = ['shutdown', 'fs.delete', 'proc.list', 'http.proxy', 'ui.dialog', ''];
    String extension(String name, List<String> granted) => h.extension(name, '''
      $raw
      local loading
      do ${resultsOf({for (final op in undeclared) op: 'raw("$op")'})} loading = results end
      den.command("$name", function()
        ${resultsOf({for (final op in undeclared) op: 'raw("$op")'})}
        return den.json.encode({ loading = loading, running = results })
      end)
    ''', capabilities: granted);
    final core = await h.core(extensions: [extension('none', []), extension('all', capabilities)]);

    for (final name in ['none', 'all']) {
      final refused = {
        for (final op in undeclared) op: {'error': '$name: unknown host function "$op"'},
      };
      expect(await run(core, name), {'loading': refused, 'running': refused});
    }
  });
}
