import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Runs /[name] [args] and returns its `command_end`.
Future<Map<String, Object?>> command(Core core, String name, [String args = '']) {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': args});
  return end;
}

/// Presses [key] on the row [id] of the list of /[name] and returns the `list` message that answers.
Future<Map<String, Object?>> act(Core core, String name, String key, String id) {
  final list = core.messages.firstWhere((m) => m['type'] == 'list');
  core.send({'type': 'action', 'command': name, 'key': key, 'row': id});
  return list;
}

/// The labels of the rows in [message], a `command_end` or a `list`.
List<Object?> labels(Map<String, Object?> message) => [
  for (final row in (message['list'] as Map)['rows'] as List) (row as Map)['label'],
];

const _lamps = '''
  local lamps = { { id = 1, name = "desk", on = true }, { id = 2, name = "door", on = false } }
  local function lamp_of(id)
    for _, lamp in ipairs(lamps) do
      if lamp.id == math.tointeger(tonumber(id)) then return lamp end
    end
  end
  local function list()
    local rows = {}
    for i, lamp in ipairs(lamps) do
      rows[i] = { id = lamp.id, mark = "*", color = lamp.on and "good" or "dim", label = lamp.name,
        values = { lamp.on and "on" or { text = "off", color = "dim" } } }
    end
    return { title = "lamps", empty = "no lamps", rows = rows, actions = {
      { key = "enter", label = "on or off", run = function(id) lamp_of(id).on = not lamp_of(id).on end },
      { key = "ctrl+r", label = "about", run = function(id) return "About " .. lamp_of(id).name .. "\\27[1m!\\r\\nEnd" end },
      { key = "ctrl+x", label = "remove", run = function(id)
        if id == "1" then error("the desk lamp stays", 0) end
        table.remove(lamps, math.tointeger(tonumber(id)))
      end },
    } }
  end
  den.command("lamps", list, { description = "Lamps" })
''';

void main() {
  test('a command gives a list as data; an action runs with the id of the row, and the new list follows', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [h.extension('lamps', _lamps)]);
    final end = await command(core, 'lamps');
    expect(end['text'], isNull);
    expect(end['list'], {
      'title': 'lamps',
      'empty': 'no lamps',
      'rows': [
        {
          'id': '1',
          'mark': '*',
          'label': 'desk',
          'color': 'good',
          'values': [
            {'text': 'on'},
          ],
        },
        {
          'id': '2',
          'mark': '*',
          'label': 'door',
          'color': 'dim',
          'values': [
            {'text': 'off', 'color': 'dim'},
          ],
        },
      ],
      'actions': [
        {'key': 'enter', 'label': 'on or off'},
        {'key': 'ctrl+r', 'label': 'about'},
        {'key': 'ctrl+x', 'label': 'remove'},
      ],
    });

    final turned = await act(core, 'lamps', 'enter', '2');
    expect((turned['command'], turned['text'], turned['problem']), ('lamps', null, null));
    expect(((turned['list'] as Map)['rows'] as List).last, containsPair('color', 'good'));

    final page = await act(core, 'lamps', 'ctrl+r', '2');
    expect(page['text'], 'About door!\nEnd', reason: 'no escape sequence reaches the terminal');
    expect(labels(await act(core, 'lamps', 'ctrl+x', '2')), ['desk']);
  });

  test('the error of an action comes with the list, not into the session', () async {
    final h = Harness.create();
    final core = await h.core(extensions: [h.extension('lamps', _lamps)]);
    expect((await act(core, 'lamps', 'enter', '1'))['problem'], '/lamps shows no list');
    await command(core, 'lamps');
    final failed = await act(core, 'lamps', 'ctrl+x', '1');
    expect(failed['problem'], 'the desk lamp stays');
    expect(labels(failed), ['desk', 'door']);
    expect((await act(core, 'lamps', 'enter', '7'))['problem'], 'the row is gone');
    expect((await act(core, 'lamps', 'ctrl+g', '1'))['problem'], 'the list has no action ctrl+g');
    expect(h.entries.where((e) => e['type'] == 'error'), isEmpty);
  });

  test('an extension tells that its list changed; the client asks again, with the same argument', () async {
    final h = Harness.create();
    final ext = h.extension('jobs', '''
      local done = {}
      den.command("work", function() return "all" end, { subcommands = {
        { name = "of", description = "Of one", argument = { name = "who", description = "Who", required = true },
          run = function(who)
            return { title = "work of " .. who, rows = { { id = "a", label = done[who] and "done" or "runs" } } }
          end },
      } })
      den.command("finish", function(who)
        done[who] = true
        den.ui.list_changed("work")
      end, { argument = { name = "who", description = "Who" } })
      den.command("other", function() den.ui.list_changed("jobs") end)
    ''');
    final core = await h.core(extensions: [ext]);
    expect(labels(await command(core, 'work', 'of Ada')), ['runs']);
    final changed = core.messages.firstWhere((m) => m['type'] == 'list_changed');
    await command(core, 'finish', 'Ada');
    expect((await changed)['command'], 'work');
    final list = core.messages.firstWhere((m) => m['type'] == 'list');
    core.send({'type': 'list', 'command': 'work'});
    expect(labels(await list), ['done']);

    final error = core.messages.firstWhere((m) => m['type'] == 'error');
    await command(core, 'other');
    expect((await error)['message'], contains('den.ui.list_changed: this extension has no command "jobs"'));
  });

  test('a change while the command still makes its list is not lost', () async {
    final h = Harness.create();
    final ext = h.extension('slow', '''
      local state = "runs"
      den.command("slow", function()
        local label = state
        den.task(function() state = "done" den.ui.list_changed("slow") end)
        den.sleep(20)
        return { title = "slow", rows = { { id = "a", label = label } } }
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    final seen = <Object?>[];
    core.messages.listen((m) => seen.add(m['type']));
    expect(labels(await command(core, 'slow')), ['runs']);
    await pumpEventQueue();
    expect(seen.skip(seen.indexOf('command_end')), contains('list_changed'));
  });

  test('an action runs during a turn', () async {
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            {'id': '1', 'name': 'wait', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
      ]);
    final ext = h.extension('gate', '''
      local open = false
      den.command("gate", function()
        return { title = "gate", rows = { { id = "g", label = open and "open" or "shut" } },
          actions = { { key = "enter", label = "opens", run = function() open = true end } } }
      end)
      den.tool({ name = "wait", run = function()
        while not open do den.sleep(5) end
        return "open"
      end })
    ''');
    final core = await h.core(extensions: [ext]);
    await command(core, 'gate');
    final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
    final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'go'});
    await running;
    // The tool ends only after this.
    expect(labels(await act(core, 'gate', 'enter', 'g')), ['open']);
    expect((await end)['text'], 'Done.');
  });

  test('a command that never gives its list again does not hold the lists of the others', () async {
    final h = Harness.create();
    final stuck = h.extension('stuck', '''
      local runs = 0
      den.command("stuck", function()
        runs = runs + 1
        while runs > 1 do den.sleep(5) end
        return { title = "stuck", rows = { { id = 1, label = "a" } } }
      end)
    ''');
    final core = await h.core(extensions: [stuck, h.extension('lamps', _lamps)]);
    await command(core, 'stuck');
    await command(core, 'lamps');
    core.send({'type': 'list', 'command': 'stuck'});
    final answer = await act(core, 'lamps', 'enter', '2').timeout(const Duration(seconds: 5));
    expect((answer['command'], answer['problem']), ('lamps', null));
  });

  test('a wrong list after an action leaves the one before, and its actions still run', () async {
    final h = Harness.create();
    final ext = h.extension('fuse', '''
      local broken = false
      den.command("fuse", function()
        return { title = "fuse", rows = broken and { {} } or { { id = 1, label = "whole" } }, actions = {
          { key = "ctrl+x", label = "breaks", run = function() broken = true end },
          { key = "enter", label = "mends", run = function() broken = false end } } }
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    await command(core, 'fuse');
    for (var i = 0; i < 2; i++) {
      final failed = await act(core, 'fuse', 'ctrl+x', '1');
      expect((failed['problem'], failed['list']), ('a row needs an id: a text or a number', null));
    }
    final mended = await act(core, 'fuse', 'enter', '1');
    expect(mended['problem'], isNull);
    expect(labels(mended), ['whole']);
  });

  test('den frees the functions of a list that it does not show', () async {
    final h = Harness.create();
    // A state has 64 MB, and each list here takes 4 MB while den holds its function.
    final ext = h.extension('big', '''
      local runs = 0
      den.command("big", function()
        runs = runs + 1
        local data = (tostring(runs) .. "-"):rep(4 * 1024 * 1024 // 2)
        return { title = "big", rows = runs % 2 == 0 and { {} } or { { id = 1, label = "run " .. runs } },
          actions = { { key = "enter", label = "size", run = function() return tostring(#data) end } } }
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    await command(core, 'big');
    for (var run = 2; run < 40; run++) {
      final wrong = run.isEven;
      final list = core.messages.firstWhere((m) => m['type'] == 'list');
      core.send({'type': 'list', 'command': 'big'});
      expect((await list)['problem'], wrong ? startsWith('a row needs an id') : isNull, reason: 'run $run');
    }
  });

  test('after /reload, the list comes from the new extension', () async {
    final h = Harness.create();
    final dir = h.extension('lamps', _lamps);
    final core = await h.core(extensions: [dir]);
    await command(core, 'lamps');
    h.extension('lamps', _lamps.replaceAll('"door"', '"hall"'));
    await command(core, 'reload');
    final list = core.messages.firstWhere((m) => m['type'] == 'list');
    core.send({'type': 'list', 'command': 'lamps'});
    expect(labels(await list), ['desk', 'hall']);
    expect((await act(core, 'lamps', 'enter', '2'))['problem'], isNull);
  });

  test('rows of a group stand together, and those without one come first', () async {
    final h = Harness.create();
    final ext = h.extension('mixed', '''
      den.command("mixed", function()
        return { title = "mixed", rows = {
          { id = 1, label = "a", group = "Runs" }, { id = 2, label = "b", group = "Agents" },
          { id = 3, label = "c", group = "Runs" }, { id = 4, label = "d" } } }
      end)
    ''');
    final end = await command(await h.core(extensions: [ext]), 'mixed');
    expect(labels(end), ['d', 'a', 'c', 'b']);
    expect((end['list'] as Map)['rows'], contains(containsPair('group', 'Agents')));
  });

  const row = '{ id = "a", label = "a" }';
  const action = '{ key = "enter", label = "x", run = function() end }';
  for (final (list, problem) in [
    ('{ "a" }', 'the list must be a table with names'),
    ('{}', 'the list needs a title'),
    ('{ title = "t", row = {} }', 'the list has an unknown field "row"; known: actions, empty, rows, title'),
    ('{ title = "t", rows = { a = 1 } }', 'rows must be a list'),
    ('{ title = "t", rows = { { label = "a" } } }', 'a row needs an id'),
    ('{ title = "t", rows = { $row, $row } }', 'two rows have the id "a"'),
    ('{ title = "t", rows = { { id = "a", lable = "a" } } }', 'a row has an unknown field "lable"; known: '),
    ('{ title = "t", rows = { { id = "a", color = "pink" } } }', 'color must be'),
    ('{ title = "t", actions = { { label = "x", run = print } } }', 'an action needs a key'),
    ('{ title = "t", actions = { { key = "enter", run = print } } }', 'an action needs a label'),
    ('{ title = "t", actions = { { key = "enter", label = "x" } } }', 'the action enter needs a function run'),
    ('{ title = "t", actions = { { key = "x", label = "x", run = print } } }', 'use enter, or ctrl+ with a letter'),
    ('{ title = "t", actions = { { key = "ctrl+a", label = "x", run = print } } }', 'den or the terminal uses ctrl+a'),
    ('{ title = "t", actions = { $action, $action } }', 'two actions have the key enter'),
  ]) {
    test('a wrong list is an error of the command: $list', () async {
      final h = Harness.create();
      final core = await h.core(
        extensions: [h.extension('wrong', 'den.command("wrong", function() return $list end)')],
      );
      final error = core.messages.firstWhere((m) => m['type'] == 'error');
      final end = await command(core, 'wrong');
      expect((end['failed'], end['list']), (true, null));
      expect((await error)['message'], allOf(startsWith('/wrong: '), contains(problem)));
    });
  }

  test('no list takes a key that the input or den uses', () async {
    final used = {
      for (final action in keyActions)
        for (final key in action.keys)
          if (RegExp(r'^ctrl\+[a-z]$').hasMatch(key)) key,
    };
    expect(used, isNotEmpty);
    expect(used.where((key) => listKeyProblem(key) == null), ['ctrl+d'], reason: 'it exits only from the empty input');
    expect(['enter', 'ctrl+d', 'ctrl+r', 'ctrl+x'].map(listKeyProblem), everyElement(isNull));
  });

  test('an action can ask for a second press of its key', () async {
    final h = Harness.create();
    final ext = h.extension('notes', '''
      den.command("notes", function() return { title = "notes", actions = {
        { key = "ctrl+d", label = "deletes", confirm = true, run = function() end },
        { key = "ctrl+x", label = "stops", confirm = false, run = function() end } } } end)
    ''');
    final list = (await command(await h.core(extensions: [ext]), 'notes'))['list'] as Map;
    expect(list['actions'], [
      {'key': 'ctrl+d', 'label': 'deletes', 'confirm': true},
      {'key': 'ctrl+x', 'label': 'stops'},
    ]);
  });

  test('den -p prints the rows as text', () async {
    final h = Harness.create();
    final ext = h.extension('show', '''
      den.command("show", function()
        return { title = "things", rows = {
          { id = 1, mark = "*", label = "one", values = { "on", { text = "5 tools", color = "dim" } } },
          { id = 2, label = "two", since = den.now() - 65000, group = "Later" },
          { id = 3, label = "three", bar = 0.5, group = "Later" } } }
      end)
      den.command("none", function() return { title = "things", empty = "nothing here" } end)
    ''');
    Future<(int, String, String)> run(String prompt) => h.cli(['-e', ext, '--provider', 'echo', '-p', prompt]);
    final (code, out, err) = await run('/show');
    expect((code, err), (0, ''));
    expect(out, matches(r'^\* one  on 5 tools\nLater\n  two  1m0\ds\n  three  50%\n$'));
    expect(await run('/none'), (0, 'nothing here\n', ''));
  });
}
