import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'reload_test.dart' show reload;
import 'support/harness.dart';

/// Writes Lua files beside the `init.lua` in [dir], by path such as `text/cut.lua`.
void modules(String dir, Map<String, String> files) {
  for (final MapEntry(key: path, value: source) in files.entries) {
    File('$dir/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(source);
  }
}

/// Runs the command /[name] and returns its text, or the message of its error.
Future<Object?> run(Core core, String name) async {
  final failed = core.messages.firstWhere((m) => m['type'] == 'error' || m['type'] == 'command_end');
  final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': ''});
  return (await failed)['message'] ?? (await done)['text'];
}

/// Why the extension in [dir] did not load.
Future<Object?> startError(Harness h, String dir) async =>
    ((await h.core(extensions: [dir])).info['warnings'] as List).single;

void main() {
  test('require runs a module once; a dot stands for a subdirectory', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      local count = require("count")
      count.n = count.n + 1
      den.command("count", function() return require("text.show")(require("count").n) end)
    ''');
    modules(dir, {
      'count.lua': 'return { n = 1 }',
      'text/show.lua': 'local name = ... return function(value) return name .. " " .. value end',
    });

    expect(await run(await h.core(extensions: [dir]), 'count'), 'text.show 2');
  });

  test('den reads modules at the load and at /reload, never at require', () async {
    final h = Harness.create();
    final dir = h.extension('mine', 'den.command("late", function() return require("late") end)');
    modules(dir, {'late.lua': 'return "one"'});
    final core = await h.core(extensions: [dir]);

    modules(dir, {'late.lua': 'return "two"'});
    expect(await run(core, 'late'), 'one');
    await reload(core);
    File('$dir/late.lua').deleteSync();
    expect(await run(core, 'late'), 'two');
  });

  test('two extensions never share a module', () async {
    final h = Harness.create();
    final dirs = [
      for (final name in ['a', 'b'])
        h.extension(name, '''
          local state = require("state")
          state.n = state.n + 1
          den.command("$name", function() return state.name .. state.n end)
        '''),
    ];
    for (final dir in dirs) {
      modules(dir, {'state.lua': 'return { n = 0, name = "${dir.split('/').last}" }'});
    }
    final core = await h.core(extensions: dirs);

    expect([await run(core, 'a'), await run(core, 'b')], ['a1', 'b1']);
  });

  test('a missing or broken module gives an error that names it', () async {
    final h = Harness.create();
    var dir = h.extension('mine', 'require("text.cut")');
    expect(await startError(h, dir), allOf(contains('mine:1:'), contains('no module "text.cut"')));

    modules(dir, {'text/cut.lua': 'return {'});
    expect(await startError(h, dir), contains('mine/text/cut.lua:1:'));
    modules(dir, {'text/cut.lua': '\nerror("no scissors")'});
    expect(await startError(h, dir), contains('mine/text/cut.lua:2: no scissors'));
  });

  test('a den module that this den does not have says to update den', () async {
    final h = Harness.create();
    final dir = h.extension('mine', 'require("den.future")');
    // An extension cannot supply one either.
    modules(dir, {'den/future.lua': 'return 1'});
    expect(await startError(h, dir), allOf(contains('"den.future"'), contains('update den')));
  });

  test('an extension cannot replace a den module', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      den.command("kind", function() return type(require("den.paths")) end)
    ''');
    modules(dir, {'den/paths.lua': 'return "mine"'});
    expect(await run(await h.core(extensions: [dir]), 'kind'), 'table');
  });

  test('den.paths finds the directories of the user and joins paths', () async {
    final h = Harness.create();
    final dir = h.extension(
      'mine',
      '''
      local paths = require("den.paths")
      den.command("dirs", function()
        return table.concat({ tostring(paths.home()), tostring(paths.den()), tostring(paths.pi()) }, "\\n")
      end)
      den.command("join", function()
        return paths.join("a") .. "\\n" .. paths.join("a/", "b", "c.md") .. "\\n" .. paths.join("/", "b")
          .. "\\n" .. ("x"):gsub("x", function(x) return paths.join(x, x) end)
      end)
    ''',
      capabilities: ['env'],
    );
    final sep = Platform.pathSeparator;
    Future<Object?> dirs(Map<String, String> env) async => run(await h.core(extensions: [dir], env: env), 'dirs');

    expect(await dirs({'HOME': 'h'}), 'h\nh$sep.den\nh$sep.pi${sep}agent');
    expect(await dirs({'USERPROFILE': 'u', 'PI_CODING_AGENT_DIR': ''}), 'u\nu$sep.den\nu$sep.pi${sep}agent');
    expect(await dirs({'HOME': 'h', 'PI_CODING_AGENT_DIR': 'p'}), 'h\nh$sep.den\np');
    expect(await dirs({}), 'nil\nnil\nnil');
    expect(await run(await h.core(extensions: [dir]), 'join'), 'a\na${sep}b${sep}c.md\n${sep}b\nx${sep}x');
  });

  test('modules that load each other give an error that names them', () async {
    final h = Harness.create();
    final dir = h.extension('mine', 'require("a")');
    modules(dir, {'a.lua': 'require("b")', 'b.lua': 'require("sub.c")', 'sub/c.lua': 'require("a")'});
    expect(await startError(h, dir), contains('modules load each other: a -> b -> sub.c -> a'));
  });

  test('a module that failed can load later', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      local ok = pcall(require, "picky")
      ready = true
      den.command("picky", function() return tostring(ok) .. " " .. require("picky") end)
    ''');
    modules(dir, {'picky.lua': 'if not ready then error("not yet") end return "ready"'});
    expect(await run(await h.core(extensions: [dir]), 'picky'), 'false ready');
  });

  test('two tasks that need a module at the same time run it once', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      runs = 0
      den.command("both", function()
        local seen = {}
        for i = 1, 2 do den.task(function() seen[i] = require("slow") end) end
        while not (seen[1] and seen[2]) do den.sleep(1) end
        return seen[1].name .. " " .. runs .. " " .. tostring(seen[1] == seen[2])
      end)
    ''');
    modules(dir, {'slow.lua': 'den.sleep(30) runs = runs + 1 return { name = "slow" }'});
    expect(await run(await h.core(extensions: [dir]), 'both'), 'slow 1 true');
  });

  test('a module that spent the budget does not block the next require', () async {
    final h = Harness.create();
    final dir = h.extension('mine', 'den.command("loop", function() return require("loop") end)');
    modules(dir, {'loop.lua': 'if not again then again = true while true do end end return "fine"'});
    final core = await h.core(extensions: [dir]);
    expect(await run(core, 'loop'), contains('instruction budget exceeded'));
    expect(await run(core, 'loop'), 'fine');
  });

  test('the capabilities and the memory cap hold in a module', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      den.command("read", function() return require("read") end)
      den.command("big", function() return require("big") end)
    ''');
    modules(dir, {'read.lua': 'return require("den.paths").home()', 'big.lua': 'return #("x"):rep(100 * 1024 * 1024)'});
    final core = await h.core(extensions: [dir]);
    expect(await run(core, 'read'), contains('"env"'));
    expect(await run(core, 'big'), contains('not enough memory'));
  });

  test('an installed git extension has its modules', () async {
    final h = Harness.create();
    final repo = Directory('${h.root.path}/repo')..createSync();
    runGit(repo.path, ['init', '--quiet']);
    modules(repo.path, {
      'extension.json': jsonEncode({'name': 'mine'}),
      'init.lua': 'den.command("hello", function() return require("parts.hello") end)',
      'parts/hello.lua': 'return "Hello."',
    });
    runGit(repo.path, ['add', '-A']);
    runGit(repo.path, ['commit', '--quiet', '-m', 'one']);

    expect((await h.cli(['install', Uri.file(repo.path).toString(), '--yes'])).$1, 0);
    expect(await run(await h.core(), 'hello'), 'Hello.');
  });

  test('links to directories and hidden directories hold no modules', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      den.command("find", function()
        return tostring(pcall(require, "up.count")) .. " " .. tostring(pcall(require, ".hidden.x"))
      end)
    ''');
    modules(dir, {'count.lua': 'return 1', '.hidden/x.lua': 'return 1'});
    Link('$dir/up').createSync(dir);
    expect(await run(await h.core(extensions: [dir]), 'find'), 'false false');
  }, testOn: '!windows');

  test('a link to a Lua file holds a module only when its target is in the directory', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      den.command("find", function()
        local found = {}
        for _, name in ipairs({ "near", "text.near", "far", "sibling", "gone" }) do
          if pcall(require, name) then found[#found + 1] = name end
        end
        return table.concat(found, " ")
      end)
    ''');
    modules(dir, {'cut.lua': 'return 1', 'text/own.lua': 'return 1'});
    // The second name starts with the name of the directory.
    modules(h.root.path, {'far.lua': 'return 1', 'ext/mine-2/far.lua': 'return 1'});
    Link('$dir/near.lua').createSync('cut.lua');
    Link('$dir/text/near.lua').createSync('../cut.lua');
    Link('$dir/far.lua').createSync('${h.root.path}/far.lua');
    Link('$dir/sibling.lua').createSync('../mine-2/far.lua');
    Link('$dir/gone.lua').createSync('nowhere.lua');
    expect(await run(await h.core(extensions: [dir]), 'find'), 'near text.near');
  }, testOn: '!windows');
}
