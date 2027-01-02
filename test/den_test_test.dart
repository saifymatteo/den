import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'collection_test.dart' show collection;
import 'modules_test.dart' show modules;
import 'support/harness.dart';

/// Runs `den test` on [dir] and returns (exit code, stdout, stderr).
Future<(int, String, String)> denTest(String dir) async {
  final (out, err) = (StringBuffer(), StringBuffer());
  final code = await runCli(['test', dir], out: out, err: err);
  return (code, '$out', '$err');
}

/// Runs the Lua [tests] of the extension [source]. They follow `local test = require("den.test")` on line 1.
Future<(int, String)> run(
  String source,
  String tests, {
  List<String> capabilities = const [],
  Map<String, String> files = const {},
}) async {
  final dir = Harness.create().extension('mine', source, capabilities: capabilities);
  modules(dir, {'test/mine_test.lua': 'local test = require("den.test")\n$tests', ...files});
  final (code, out, err) = await denTest(dir);
  return (code, '$out$err');
}

/// Expects that all [tests] pass.
Future<void> passes(
  String source,
  String tests, {
  List<String> capabilities = const [],
  Map<String, String> files = const {},
}) async {
  final (code, out) = await run(source, tests, capabilities: capabilities, files: files);
  expect(code, 0, reason: out);
  expect(out, isNot(contains('\n0 passed')));
}

const _shout = '''
den.tool({
  name = "shout",
  description = "Shouts",
  parameters = { type = "object" },
  run = function(input, call)
    call.output("...\\n")
    if input.text == "" then error("nothing to shout", 0) end
    return input.text:upper()
  end,
})
''';

void main() {
  test('a test calls a tool and checks its result', () async {
    await passes(_shout, '''
      test("shouts", function()
        local result = test.tool("shout", { text = "hi" })
        test.equal(result, { content = "HI", is_error = false })
        test.equal(test.messages("tool_output")[1].text, "...\\n")
      end)
      test("says what is wrong", function()
        test.equal(test.tool("shout", { text = "" }), { content = "nothing to shout", is_error = true })
        test.fails(function() test.tool("whisper", {}) end, 'no tool "whisper"')
      end)
    ''');
  });

  test('a test sends an event and gets what the handlers answer', () async {
    await passes(
      '''
      den.on("prompt", function(event) return { text = event.text .. "!", note = "loud" } end)
      den.on("prompt", function(event) return event.text .. "?" end)
      den.on("before_turn", function(event) return "Be " .. event.prompt end)
      den.on("before_turn", function() return "Go." end)
      den.on("before_turn", function() return { message = "It is late." } end)
      den.on("tool_call", function(event) if event.name == "bash" then return { block = "no bash" } end end)
      den.on("tool_output", function(event) return (event.text:gsub("a", "b")) end)
      den.on("tool_result", function(event) if event.name == "read" then return { content = event.content .. "+" } end end)
      den.on("compact", function(event) return #event.messages .. event.summary end)
      den.on("stop", function(event) if event.error then error("oh no") end end)
      ''',
      '''
      test("answers", function()
        test.equal(test.event("prompt", { text = "hi" }), { text = "hi!?", notes = { "loud" }, received = false })
        test.equal(test.event("before_turn", { prompt = "kind" }),
          { system = "Be kind\\n\\nGo.", messages = { "It is late." } })
        test.equal(test.event("tool_call", { id = "1", name = "bash", input = {} }), "no bash")
        test.equal(test.event("tool_call", { id = "1", name = "read", input = {} }), nil)
        test.equal(test.event("tool_output", { id = "1", text = "aha" }), "bhb")
        test.equal(test.event("tool_result", { id = "1", name = "read", content = "x" }),
          { id = "1", content = "x+", is_error = false })
        test.equal(test.event("compact", { summary = " in all", messages = { {}, {} } }), "2 in all")
        test.equal(test.event("stop", { text = "bye" }), nil)
        test.fails(function() test.event("stop", { error = "x" }) end, "oh no")
        test.equal(test.fails(function() test.event("lunch") end), 'mine/test/mine_test.lua:14: unknown event "lunch"')
      end)
      ''',
    );
  });

  test('a test runs a command and sees the messages of den', () async {
    await passes(
      '''
      den.on("session_start", function(event)
        den.ui.widget("w", { title = event.interactive and "TUI" or "headless", rows = {} })
      end)
      den.command("greet", function(name)
        if name == "" then error("who?", 0) end
        return "Hello " .. name
      end, { argument = { name = "name", description = "Whom to greet" } })
      den.command("ask", function(text) den.prompt(text) end,
        { argument = { name = "text", description = "The question", required = true } })
      den.command("later", function() den.task(function() den.sleep(20) den.ui.status("s", "late") end) end)
      ''',
      '''
      test("commands", function()
        test.equal(test.command("greet", "you"), "Hello you")
        test.fails(function() test.command("greet") end, "/greet: who?")
        test.fails(function() test.command("nope") end, "unknown command /nope")
      end)
      test("a command that prompts waits for the turn", function()
        test.replies({ { text = "Fine." } })
        test.command("ask", "How are you?")
        test.equal(test.messages("prompt")[1].text, "How are you?")
        test.equal(test.messages("turn_end")[1].text, "Fine.")
      end)
      test("work in the background", function()
        test.command("later")
        local status = test.wait(function() return test.messages("status")[1] end)
        test.equal(status.text, "late")
      end)
      test("headless", function() test.equal(test.messages("widget")[1].widget.title, "headless") end)
      test("the TUI", { interactive = true }, function() test.equal(test.messages("widget")[1].widget.title, "TUI") end)
      ''',
      capabilities: ['prompt'],
    );
  });

  test('a test says whether den owns the terminal; without a value it does when someone drives it', () async {
    await passes(
      '''
      local who
      den.on("session_start", function(event) who = { event.interactive, event.terminal } end)
      den.command("who", function() return den.json.encode(who) end)
      ''',
      '''
      test("headless", function() test.equal(test.command("who"), "[false,false]") end)
      test("the TUI", { interactive = true }, function() test.equal(test.command("who"), "[true,true]") end)
      test("no terminal", { interactive = true, terminal = false }, function()
        test.equal(test.command("who"), "[true,false]")
      end)
      ''',
    );
  });

  test('a test gets the list of a command as data and runs its actions', () async {
    await passes(
      '''
      local jobs = { { name = "build", state = "runs" }, { name = "lint", state = "done" } }
      den.command("jobs", function()
        local rows = {}
        for i, job in ipairs(jobs) do rows[i] = { id = i, label = job.name, values = { job.state } } end
        return { title = "jobs", empty = "no jobs", rows = rows, actions = {
          { key = "enter", label = "output", run = function(id) return "output of " .. id end },
          { key = "ctrl+x", label = "stop", run = function(id)
            local job = jobs[tonumber(id)]
            if job.state ~= "runs" then error(job.name .. " is over", 0) end
            job.state = "stopped"
            den.ui.list_changed("jobs")
          end },
        } }
      end)
      ''',
      '''
      test("the list", function()
        test.equal(test.command("jobs"), { title = "jobs", empty = "no jobs",
          rows = { { id = "1", label = "build", values = { { text = "runs" } } },
            { id = "2", label = "lint", values = { { text = "done" } } } },
          actions = { { key = "enter", label = "output" }, { key = "ctrl+x", label = "stop" } } })
      end)
      test("its actions", function()
        test.fails(function() test.action("jobs", "enter", 1) end, "/jobs shows no list")
        test.command("jobs")
        test.equal(test.action("jobs", "enter", 2), "output of 2")
        local text, list = test.action("jobs", "ctrl+x", 1)
        test.equal(text, nil)
        test.equal(list.rows[1].values[1].text, "stopped")
        test.equal(#test.messages("list_changed"), 1)
        test.equal(test.fails(function() test.action("jobs", "ctrl+x", 2) end), "mine/test/mine_test.lua:16: lint is over")
        test.fails(function() test.action("jobs", "enter", 9) end, "the row is gone")
      end)
      ''',
    );
  });

  test('a test cancels the turn of a form, and the extension gets the reason', () async {
    await passes(
      '''
      den.tool({ name = "ask", run = function()
        local form = { questions = { { id = "one", prompt = "Sure?", options = { { value = "yes" } } } } }
        den.ui.status("asks", den.ui.form(form).reason)
      end })
      ''',
      '''
      test("cancels", { forms = true }, function()
        test.replies({ { tool_calls = { { id = "1", name = "ask", input = {} } } } })
        test.answers({ { reason = "cancelled" } })
        test.fails(function() test.prompt("go") end, "cancelled")
        test.equal(test.messages("status")[1].text, "cancelled")
      end)
      ''',
    );
  });

  test('a test answers the forms of an extension in the order in which they open', () async {
    await passes(
      '''
      local function ask(id)
        local form = { questions = { { id = id, prompt = id .. "?", options = { { value = "yes" }, { value = "no" } } } } }
        return den.ui.form(form)
      end
      den.command("ask", function()
        if not den.ui.shows_forms() then return "no forms" end
        local first, second = ask("one"), ask("two")
        return first.answers.one.values[1] .. " " .. second.action
      end)
      ''',
      '''
      test("answers", { forms = true }, function()
        test.answers({ { answers = { one = { values = { "no" } } } }, { action = "decline" } })
        test.equal(test.command("ask"), "no decline")
        test.equal(test.messages("form")[2].questions[1].prompt, "two?")
      end)
      test("answers a form that is open", { forms = true }, function()
        local text
        den.task(function() text = test.command("ask") end)
        test.wait(function() return test.messages("form")[1] end)
        test.answers({ { answers = { one = { values = { "yes" } } } }, { action = "cancel" } })
        test.equal(test.wait(function() return text end), "yes cancel")
      end)
      test("none by default", function() test.equal(test.command("ask"), "no forms") end)
      ''',
    );
  });

  test('a test scripts the replies of the model', () async {
    await passes(_shout, '''
      test("the model shouts", function()
        test.replies({ { tool_calls = { { id = "a", name = "shout", input = { text = "hi" } } } }, { text = "Done." } })
        test.equal(test.prompt("go"), "Done.")
        test.equal(test.messages("tool_result")[1].content, "HI")
        test.replies({ { text = "Again." } })
        test.equal(test.prompt("go on"), "Again.")
        test.fails(function() test.prompt("more") end, "the script has no reply 4")
      end)
    ''');
  });

  test('a prompt raises when a handler fails in its turn, and not because of an earlier error', () async {
    await passes(
      '''
      den.on("before_turn", function(event) if event.prompt == "bad" then error("no context") end end)
      den.on("tool_call", function() error("no guard") end)
      den.command("break", function() error("broken") end)
      ''',
      '''
      test("raises", function()
        test.replies({ { text = "One." }, { text = "Two." }, { tool_calls = { { id = "a", name = "x", input = {} } } },
          { text = "Three." } })
        local problem = test.fails(function() test.prompt("bad") end, "before_turn handler failed: mine:1: no context")
        test.contains(problem, "mine/test/mine_test.lua:5: ")
        test.fails(function() test.command("break") end, "broken")
        test.equal(test.prompt("good"), "Two.")
        test.fails(function() test.prompt("tool") end, "tool_call handler failed: mine:2: no guard")
        test.equal(#test.messages("turn_end"), 3)
      end)
      ''',
    );
  });

  test('a test file can bring a tool whose output the extension changes; a reload gives records back', () async {
    await passes(
      '''
      local count = 0
      den.on("session_start", function(event) count = #event.records end)
      den.on("tool_output", function(event) return (event.text:gsub("secret", "***")) end)
      den.command("note", function() den.record({ n = 1 }) end)
      den.command("count", function() return tostring(count) end)
      ''',
      '''
      den.tool({ name = "emit", run = function(_, call) call.output("a secret\\n") return "done" end })
      test("masks", function()
        test.replies({ { tool_calls = { { id = "a", name = "emit", input = {} } } }, { text = "Done." } })
        test.prompt("go")
        test.equal(test.messages("tool_output")[1].text, "a ***\\n")
      end)
      test("remembers", function()
        test.command("note")
        test.command("reload")
        test.equal(test.command("count"), "1")
      end)
      ''',
    );
  });

  test('a provider under test can answer', () async {
    await passes(
      '''
      den.provider({ name = "parrot", context_window = 1000, stream = function(request, emit)
        emit({ type = "text", text = request.messages[#request.messages].content[1].text })
      end })
      ''',
      '''
      test("repeats", { provider = "parrot" }, function() test.equal(test.prompt("squawk"), "squawk") end)
      ''',
    );
  });

  test('the extension and its test have the capabilities of the manifest, and no more', () async {
    const read = '''
      den.tool({ name = "peek", run = function(input) return den.fs.read(input.path) end })
    ''';
    await passes(read, '''
      test("no fs", { files = { ["a.txt"] = "A" } }, function()
        test.contains(test.tool("peek", { path = "a.txt" }).content, 'needs the "fs" capability')
        test.fails(function() den.fs.read("a.txt") end, 'needs the "fs" capability')
      end)
    ''');
    await passes(
      read,
      '''
      test("fs:cwd", { files = { ["a.txt"] = "A", ["~/b.txt"] = "B" } }, function()
        test.equal(test.tool("peek", { path = "a.txt" }).content, "A")
        test.contains(test.tool("peek", { path = "../home/b.txt" }).content, "outside the working directory")
      end)
      ''',
      capabilities: ['fs:cwd'],
    );
  });

  test('the limits of a normal den hold', () async {
    await passes(
      '''
      den.command("loop", function() while true do end end)
      den.command("big", function() return ("x"):rep(100 * 1024 * 1024) end)
      ''',
      '''
      test("limits", function()
        test.fails(function() test.command("loop") end, "instruction budget exceeded")
        test.fails(function() test.command("big") end, "not enough memory")
      end)
      ''',
    );
  });

  test('a test sets files, variables, options and secrets', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '''
      den.command("show", function()
        return table.concat({ den.setting("level"), den.setting("key"), tostring(den.env("COLOR")), den.env("HOME") }, " ")
      end)
      den.command("write", function() den.fs.write("out/a.txt", "new") end)
    ''');
    File('$dir/extension.json').writeAsStringSync('''
      {"name": "mine", "capabilities": ["env", "fs", "secrets"], "settings": {
        "level": {"type": "choice", "choices": ["low", "high"], "default": "low"},
        "key": {"type": "secret"}}}
    ''');
    modules(dir, {
      'test/setup_test.lua': '''
        local test = require("den.test")
        test("defaults", function() test.contains(test.command("show"), "low  nil ") end)
        test("own values", {
          settings = { level = "high", key = "k-1" }, env = { COLOR = "red", HOME = "here" },
        }, function()
          test.equal(test.command("show"), "high k-1 red here")
          test.equal(den.secrets(), { ["mine.key"] = "k-1" })
        end)
        test("files", { files = { ["in.txt"] = "one", ["~/.den/x.json"] = "{}" } }, function()
          test.equal(den.fs.read(den.cwd() .. "/in.txt"), "one")
          test.equal(den.fs.read(den.env("HOME") .. "/.den/x.json"), "{}")
          test.command("write")
          test.equal(test.read("out/a.txt"), "new")
          test.write("~/notes.txt", "n")
          test.equal(test.read("~/notes.txt"), "n")
          test.equal(test.read("missing"), nil)
          test.fails(function() test.write("../../x", "") end, "outside the directories of the test")
        end)
        test("each test starts anew", function() test.equal(test.read("out/a.txt"), nil) end)
      ''',
    });
    final (code, out, err) = await denTest(dir);
    expect((code, err), (0, ''), reason: out);
    expect(out, contains('4 passed, 0 failed'));
  });

  test('a wrong option of a test is an error, not a surprise', () async {
    for (final (options, problem) in [
      ('{ file = {} }', 'unknown option "file"'),
      ('{ settings = { nope = 1 } }', 'extension.json has no setting "nope"'),
      ('{ env = { A = 1 } }', 'env must have texts'),
      ('{ timeout = "1" }', 'timeout must be a number'),
      ('{ terminal = "no" }', 'terminal must be true or false'),
    ]) {
      final (code, out) = await run('', 'test("x", $options, function() end)');
      expect(code, 1);
      expect(out, contains(problem), reason: options);
    }
  });

  test('a failed test shows its name, the place and the difference; the others run', () async {
    final (code, out) = await run(_shout, '''
      test("good", function() end)
      test("bad", function()
        test.equal({ rows = { { n = 1 }, { n = 2 } } }, { rows = { { n = 1 }, { n = 3 } } })
      end)
      test("long", function() test.equal("a\\nb\\nc", "a\\nB\\nc") end)
      test("plain", function() assert(false, "plain words") end)
    ''');

    expect(code, 1);
    expect(out, contains('ok    good'));
    expect(
      out.replaceAll('\r', ''),
      stringContainsInOrder([
        'FAIL  bad (mine/test/mine_test.lua:3)',
        'mine/test/mine_test.lua:4: not equal at .rows[2].n',
        'expected: 3',
        'actual:   2',
        'FAIL  long',
        'not equal at line 2',
        'expected: "B"',
        'actual:   "b"',
        'FAIL  plain (mine/test/mine_test.lua:7)',
        'plain words',
        '1 passed, 3 failed',
      ]),
    );
  });

  test('an error of a den function names the line that called it', () async {
    await passes(
      '''
      den.tool({ name = "direct", run = function()
        local text = den.fs.read("none")
        return text
      end })
      den.tool({ name = "module", run = function()
        local text = require("reader").read()
        return text
      end })
      den.tool({ name = "den_module", run = function()
        local home = require("den.paths").home()
        return home
      end })
      den.tool({ name = "no_value", run = function()
        den.record(1)
        return ""
      end })
      den.on("steer", function()
        local text = den.fs.read("none")
        return text
      end)
      ''',
      '''
      test("in the test", function()
        local problem = test.fails(function() local _ = den.fs.read("none") end)
        test.equal(problem:sub(1, 27), "mine/test/mine_test.lua:3: ")
      end)
      test("in the extension", function()
        local function place(tool) return test.tool(tool).content:match("^(.-:%d+): ") end
        test.equal(place("direct"), "mine:2")
        test.equal(place("module"), "mine/reader.lua:3")
        test.equal(place("den_module"), "mine:10")
        test.equal(place("no_value"), "mine:14")
        test.fails(function() test.event("steer") end, "failed: mine:18: ")
      end)
      ''',
      capabilities: ['fs'],
      files: {
        'reader.lua': 'local reader = {}\nfunction reader.read()\n  return (den.fs.read("none"))\nend\nreturn reader',
      },
    );

    final (code, out) = await run(
      '',
      '''
      test("called", function()
        local text = den.fs.read("none")
        return text
      end)
      test("returned", function() return den.fs.read("none") end)
      test("waited", function() test.wait(function() return den.fs.read("none") end) end)
      ''',
      capabilities: ['fs'],
    );
    expect(code, 1);
    expect(out, contains('mine/test/mine_test.lua:3: '));
    // Lua forgets the line of a `return f()`. The place of the test stands beside its name; no line of den does.
    expect(out, isNot(matches(RegExp(r'^\s*(mine|prelude):\d+:', multiLine: true))));
  });

  test('an error of den in the background shows with a failed test', () async {
    final (code, out) = await run(
      'den.on("session_start", function() error("broken start") end)',
      'test("x", function() error("mine") end)',
    );
    expect(code, 1);
    expect(out, contains('broken start'));
  });

  test('a test that hangs fails at its limit', () async {
    final (code, out) = await run(
      'den.command("hang", function() while true do den.sleep(5) end end)',
      'test("hangs", { timeout = 100 }, function() test.command("hang") end)\ntest("next", function() end)',
    );
    expect(code, 1);
    expect(out, allOf(contains('no end after 100 ms'), contains('ok    next')));

    final (code2, out2) = await run(
      'den.on("session_start", function() while true do den.sleep(5) end end)',
      'test("start", { timeout = 100 }, function() end)',
    );
    expect(code2, 1);
    expect(out2, contains('no end after 100 ms'));
  });

  test('a test runs by its name, so a file can define them in any order, but never two of a name', () async {
    final names = [for (var i = 0; i < 9; i++) 't$i = true'].join(', ');
    await passes('', '''
      for name in pairs({ $names }) do
        test(name, function() test.write("name", name) test.equal(test.read("name"), name) end)
      end
    ''');
    final (code, out) = await run('', 'test("x", function() end)\ntest("x", function() end)');
    expect(code, 1);
    expect(out, contains('mine/test/mine_test.lua:3: two tests have the name "x"'));
    // A name that changes from run to run would never run its test.
    final (code2, out2) = await run('', 'test(tostring({}) .. den.now(), function() end)');
    expect(code2, 1);
    expect(out2, contains('did not define this test again'));
  });

  test('a broken extension or test file fails', () async {
    final (code, out) = await run('error("no start")', 'test("x", function() end)');
    expect(code, 1);
    expect(out, contains('no start'));
    final (code2, out2) = await run('', 'test(');
    expect(code2, 1);
    expect(out2, contains('mine/test/mine_test.lua:'));
  });

  test('without tests or without an extension, den test fails', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '');
    for (final (at, problem) in [(dir, 'no tests'), (h.workDir, 'extension.json')]) {
      final (code, out, err) = await denTest(at);
      expect((code, out), (1, ''));
      expect(err, contains(problem));
    }
  });

  test('test files load modules and helpers; a normal den loads nothing from test/', () async {
    const files = {'cut.lua': 'return "cut"', 'test/helper.lua': 'return "helper " .. require("cut")'};
    await passes(
      'found = tostring(pcall(require, "test.helper"))  den.command("found", function() return found end)',
      '''
      test("modules", function()
        test.equal(require("test.helper"), "helper cut")
        test.equal(test.command("found"), "false")
      end)
      ''',
      files: files,
    );
  });

  test('an extension of a collection has the shared modules; the root of the collection tests them all', () async {
    final root = collection(
      Harness.create(),
      'tools',
      extensions: {'a': 'den.command("a", function() return require("shared") end)', 'b': '', 'c': ''},
      files: {
        'lib/shared.lua': 'return "shared"',
        'a/test/a_test.lua': '''
          local test = require("den.test")
          test("shared", function() test.equal(test.command("a") .. require("shared"), "sharedshared") end)
        ''',
        'b/test/b_test.lua': 'require("den.test")("bad", function() error("b is bad") end)',
      },
    );

    final (code, out, _) = await denTest('$root/a');
    expect(code, 0, reason: out);
    final (all, report, _) = await denTest(root);
    expect(all, 1);
    expect(
      report,
      stringContainsInOrder([
        'a/test/a_test.lua',
        'ok    shared',
        'b/test/b_test.lua',
        'b is bad',
        '1 passed, 1 failed',
      ]),
    );
  });

  test('a run uses neither the data directory, the sessions nor the environment of the user', () async {
    final h = Harness.create();
    final dir = h.extension('mine', '', capabilities: ['env']);
    modules(dir, {
      'test/env_test.lua': '''
        local test = require("den.test")
        test("clean", function()
          test.equal(den.env("PRIVATE_TOKEN"), nil)
          test.equal(den.env("PATH"), nil)
          test.replies({ { text = "Hi." } })
          test.prompt("hello")
        end)
      ''',
    });
    File('${h.dataDir}/settings.json').writeAsStringSync('not json');
    h.vars['PRIVATE_TOKEN'] = 'x';
    final before = Directory.systemTemp.listSync().where((e) => e.path.contains('den-test-')).length;

    final (code, out, err) = await h.cli(['test', dir]);
    expect((code, err), (0, ''), reason: out);
    expect(Directory(h.dataDir).listSync().map((e) => e.uri.pathSegments.last), ['settings.json']);
    expect(Directory.systemTemp.listSync().where((e) => e.path.contains('den-test-')).length, before);
  });
}
