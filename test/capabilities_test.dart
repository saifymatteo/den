import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// The `tool_result` entries of the log, in order.
List<Map> toolResults(Harness h) => [
  for (final e in h.entries)
    if (e['type'] == 'tool_result') e['data'] as Map,
];

Map<String, Object?> call(String id, String name, [Map<String, Object?> input = const {}]) => {
  'id': id,
  'name': name,
  'input': input,
};

void main() {
  test('a host function the extension did not declare raises a Lua error; den keeps running', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [
            call('c1', 'peek'),
            call('c2', 'read', {'path': 'a.txt'}),
          ],
        },
        {'text': 'Still here.'},
      ]);
    final ext = h.extension('nocap', '''
      den.tool({ name = "peek", description = "reads without fs", run = function()
        local ok, err = pcall(den.fs.read, "a.txt")
        return "caught=" .. tostring(not ok) .. " " .. tostring(err)
      end })
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await prompt(core, 'go');

    expect(seen.last, {'type': 'turn_end', 'text': 'Still here.'});
    final results = toolResults(h);
    expect(results[0]['content'], contains('caught=true'));
    expect(results[0]['content'], contains('needs the "fs" capability'));
    expect(results[1], {'id': 'c2', 'content': 'alpha', 'is_error': false});
  });

  test('den.env and den.fs serve an extension while it loads', () async {
    final h = Harness.create()..file('config.txt', 'from a file');
    h.vars['GREETING'] = 'from env';
    h.script([
      {'text': 'x'},
    ]);
    final ext = h.extension(
      'early',
      '''
      local env, file = den.env("GREETING"), den.fs.read("config.txt")
      den.fs.write("copy.txt", file)
      den.command("early", function() return env .. ", " .. file end)
    ''',
      capabilities: ['env', 'fs:cwd'],
    );

    final (code, out, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', '/early']);

    expect(code, 0, reason: err);
    expect(out, 'from env, from a file\n');
    expect(File('${h.workDir}/copy.txt').readAsStringSync(), 'from a file');
  });

  test('confine_files keeps read, write and edit in the working directory, at once and only while it is on', () async {
    final h = Harness.create()..file('in.txt', 'inside');
    final outside = File('${h.root.path}/out.txt')..writeAsStringSync('outside');
    final calls = {
      'tool_calls': [
        call('c1', 'read', {'path': 'in.txt'}),
        call('c2', 'read', {'path': outside.path}),
        call('c3', 'write', {'path': '../new.txt', 'content': 'x'}),
        call('c4', 'edit', {
          'path': '../out.txt',
          'edits': [
            {'oldText': 'outside', 'newText': 'changed'},
          ],
        }),
        call('c5', 'free'),
      ],
    };
    h.script([
      calls,
      {'text': 'One.'},
      calls,
      {'text': 'Two.'},
    ]);
    // An extension with files of its own does not declare `confinable`.
    final free = h.extension(
      'free',
      '''
      den.tool({ name = "free", run = function() return den.fs.read("../out.txt") end })
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(extensions: [free]);
    Future<void> confine(bool on) async {
      final saved = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({
        'type': 'settings',
        'set': [
          {'extension': 'den', 'key': 'confine_files', 'value': on},
        ],
      });
      await saved;
    }

    await confine(true);
    await prompt(core, 'go');
    expect(toolResults(h).map((r) => r['is_error']), [false, true, true, true, false]);
    expect(toolResults(h)[1]['content'], contains('is outside the working directory'));
    expect(outside.readAsStringSync(), 'outside');
    expect(File('${h.root.path}/new.txt').existsSync(), isFalse);

    await confine(false);
    await prompt(core, 'again');
    expect(toolResults(h).skip(5).map((r) => r['is_error']), everyElement(isFalse));
    expect(outside.readAsStringSync(), 'changed');
  });

  test('den.fs.temp keeps a file from other users until den closes, and refuses a path (#24)', () async {
    final h = Harness.create();
    final ext = h.extension(
      'temp',
      '''
      den.command("temp", function(name)
        den.fs.temp(name, "old")
        local path = den.fs.temp(name, "secret")
        return path
      end)
    ''',
      capabilities: ['fs'],
    );
    final core = await h.core(extensions: [ext]);
    Future<Map<String, Object?>> temp(String name) {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end' || m['type'] == 'error');
      core.send({'type': 'command', 'name': 'temp', 'args': name});
      return done;
    }

    final file = File((await temp('a.txt'))['text'] as String);

    expect(file.readAsStringSync(), 'secret');
    expect(file.path, startsWith(h.root.path));
    if (!Platform.isWindows) expect(file.parent.statSync().modeString(), 'rwx------');
    for (final bad in ['../a.txt', '..', '/a.txt']) {
      expect((await temp(bad))['message'], contains('den.fs.temp: name must be a file name'));
    }
    await core.close();
    expect(file.parent.existsSync(), isFalse);
  });

  test('the capability gate also holds while an extension loads', () async {
    final h = Harness.create();
    final ext = h.extension('early', 'den.env("HOME")');

    final (code, _, err) = await h.cli(['--provider', 'echo', '--extension', ext, '-p', 'hi']);

    expect(code, isNot(0));
    expect(err, contains('env needs the "env" capability'));
  });

  test('an unknown capability stops the load of that extension only, and names it', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hello.'},
      ]);
    final typo = h.extension('typo', 'den.command("typo", function() end)', capabilities: ['env', 'http.sever']);
    final good = h.extension('good', 'den.command("good", function() return "works" end)');
    const problem = 'extension "typo" is not loaded: unknown capabilities ["http.sever"] in extension.json';

    final flags = ['--provider', 'echo', '-e', typo, '-e', good];
    final (code, out, err) = await h.cli([...flags, '-p', '/good']);
    expect((code, out), (0, 'works\n'), reason: err);
    expect(err, contains(problem));
    // No such command, so the text goes to the model.
    expect((await h.cli([...flags, '-p', '/typo'])).$2, 'Hello.\n');

    // An installed one, whose capabilities the settings already allow.
    File('${h.dataDir}/settings.json').writeAsStringSync(
      jsonEncode({
        'extensions': {
          'typo': {
            'source': typo,
            'capabilities': ['env', 'http.sever'],
          },
        },
      }),
    );
    final core = await h.core();
    expect(core.info['warnings'], contains(startsWith(problem)));
  });

  test('/reload refuses an extension that got an unknown capability, and keeps the old one', () async {
    final h = Harness.create();
    final dir = h.extension('mine', 'den.command("mine", function() return "works" end)');
    final core = await h.core(extensions: [dir]);
    h.extension('mine', '', capabilities: ['root']);
    final errors = <Object?>[];
    core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add(m['message']));
    Future<Object?> textOf(String command) async {
      final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == command);
      core.send({'type': 'command', 'name': command});
      return (await end)['text'];
    }

    await textOf('reload');
    expect(errors.single, contains('unknown capabilities ["root"] in extension.json'));
    expect(await textOf('mine'), 'works');
  });

  group('fs limited to the working directory', () {
    // File symlinks need extra rights on Windows; the other cases still run there.
    final links = !Platform.isWindows;
    late Harness h;
    late String outside;

    setUp(() {
      h = Harness.create();
      outside = '${h.root.path}/secret.txt';
      File(outside).writeAsStringSync('secret');
      h.file('inside.txt', 'inside');
      Directory('${h.workDir}/sub').createSync();
      File('${h.workDir}/sub/nested.txt').writeAsStringSync('nested');
      if (links) {
        Link('${h.workDir}/escape').createSync(h.root.path);
        Link('${h.workDir}/secret-link.txt').createSync(outside);
        Link('${h.workDir}/inside-link.txt').createSync('${h.workDir}/inside.txt');
      }
    });

    Future<List<Map>> run(List<Map<String, Object?>> calls) async {
      h.script([
        {'tool_calls': calls},
        {'text': 'Done.'},
      ]);
      final ext = h.extension(
        'confined',
        '''
        den.tool({ name = "cat", description = "reads a file", run = function(input)
          return den.fs.read(input.path)
        end })
        den.tool({ name = "put", description = "writes a file", run = function(input)
          den.fs.write(input.path, "pwned")
          return "written"
        end })
      ''',
        capabilities: ['fs:cwd'],
      );
      final core = await h.core(extensions: [ext]);
      await prompt(core, 'go');
      return toolResults(h);
    }

    Future<List<Map>> readAll(List<String> paths) => run([
      for (final (i, p) in paths.indexed) call('r$i', 'cat', {'path': p}),
    ]);

    test('reads inside the working directory', () async {
      final results = await readAll([
        'inside.txt',
        'sub/../sub/nested.txt',
        '${h.workDir}/inside.txt',
        if (links) 'inside-link.txt',
      ]);

      expect(results.map((r) => r['content']), ['inside', 'nested', 'inside', if (links) 'inside']);
      expect(results.map((r) => r['is_error']), everyElement(false));
    });

    test('refuses paths outside it, through .., absolute paths and symlinks', () async {
      final results = await readAll([
        '../secret.txt',
        'sub/../../secret.txt',
        outside,
        if (links) ...['escape/secret.txt', 'secret-link.txt'],
      ]);

      expect(results.map((r) => r['is_error']), everyElement(true));
      for (final r in results) {
        expect(r['content'], contains('outside the working directory'));
        expect(r['content'], isNot(contains('secret\n')));
      }
    });

    test('writes inside it and refuses writes outside it', () async {
      final results = await run([
        call('w0', 'put', {'path': 'new/made.txt'}),
        call('w1', 'put', {'path': '../planted.txt'}),
        call('w2', 'put', {'path': 'new/../../planted.txt'}),
        if (links) ...[
          call('w3', 'put', {'path': 'secret-link.txt'}),
          call('w4', 'put', {'path': 'escape/planted.txt'}),
        ],
      ]);

      expect(results.first['is_error'], false);
      expect(results.skip(1).map((r) => r['is_error']), everyElement(true));
      expect(File('${h.workDir}/new/made.txt').readAsStringSync(), 'pwned');
      expect(File(outside).readAsStringSync(), 'secret');
      expect(File('${h.root.path}/planted.txt').existsSync(), isFalse);
    });
  });

  test('an extension past its memory cap fails alone; other extensions keep working', () async {
    final h = Harness.create()
      ..file('a.txt', 'alpha')
      ..script([
        {
          'tool_calls': [
            call('m1', 'hog'),
            call('m2', 'read', {'path': 'a.txt'}),
            call('m3', 'small'),
          ],
        },
        {'text': 'Survived.'},
      ]);
    final ext = h.extension('hog', '''
      den.tool({ name = "hog", description = "eats memory", run = function()
        local t = {}
        for i = 1, 1e9 do t[i] = string.rep("x", 1024) .. i end
      end })
      den.tool({ name = "small", description = "still works", run = function() return "ok" end })
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await prompt(core, 'go');

    expect(seen.last, {'type': 'turn_end', 'text': 'Survived.'});
    final results = toolResults(h);
    expect(results[0]['is_error'], true);
    expect(results[0]['content'], contains('not enough memory'));
    expect(results[1], {'id': 'm2', 'content': 'alpha', 'is_error': false});
    expect(results[2], {'id': 'm3', 'content': 'ok', 'is_error': false});
  });

  test('the bundled extensions declare their capabilities', () {
    for (final dir in Directory('extensions').listSync().whereType<Directory>()) {
      if (dir.path.endsWith('${Platform.pathSeparator}lib')) continue; // The shared modules.
      final manifest = jsonDecode(File('${dir.path}/extension.json').readAsStringSync()) as Map;
      expect(manifest['capabilities'], isA<List>(), reason: dir.path);
    }
  });
}
