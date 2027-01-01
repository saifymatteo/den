import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Asks the core for its commands: name to description.
Future<Map<Object?, Object?>> commands(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'commands');
  core.send({'type': 'commands'});
  return {for (final c in (await reply)['commands'] as List) (c as Map)['name']: c['description']};
}

/// Runs /[name] [args] and returns its text.
Future<Object?> run(Core core, String name, [String args = '']) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
  core.send({'type': 'command', 'name': name, 'args': args});
  return (await end)['text'];
}

/// Asks the core for the choices of a command or of its [subcommand].
Future<List<Object?>> choices(Core core, String command, [String? subcommand]) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'choices');
  core.send({'type': 'choices', 'command': command, 'subcommand': ?subcommand});
  final message = await reply;
  expect((message['command'], message['subcommand']), (command, subcommand));
  return message['choices'] as List;
}

void main() {
  test('commands lists the core commands and the extension commands, sorted', () async {
    final h = Harness.create();
    final ext = h.extension('hello', '''
      den.command("hello", function() return "hi" end, { description = "Say hi" })
      den.command("plain", function() return "hi" end)
    ''');
    final core = await h.core(extensions: [ext]);

    final all = await commands(core);
    expect(all['new'], 'Start a new session');
    expect(all['hello'], 'Say hi');
    expect(all['plain'], isNull);
    final names = all.keys;
    expect(names, containsAll(['compact', 'hello', 'name', 'new', 'resume', 'claude-code-status']));
    expect(names, [...names]..sort((a, b) => '$a'.compareTo('$b')));
  });

  test('an extension cannot register the core command name', () async {
    final h = Harness.create();
    final ext = h.extension('dup', 'den.command("name", function() return "x" end)');

    final core = await h.core(extensions: [ext]);
    expect(core.info['warnings'], [contains('command "name" already exists')]);
  });

  group('declared arguments', () {
    const servers = '''
      local state = { docs = "on", time = "off" }
      local function names()
        return { { value = "docs", description = state.docs }, "time" }
      end
      local server = { name = "server", description = "A server", required = true, choices = names }
      den.command("srv", function(args) return "all [" .. args .. "]" end, { description = "Servers", subcommands = {
        { name = "on", description = "Turn a server on", argument = server,
          run = function(name) state[name] = "on now" return "on " .. name end },
        { name = "refresh", description = "Read one again", run = function(what) return "one [" .. what .. "]" end,
          argument = { name = "what", description = "What to read" } },
        { name = "refresh all", description = "Read all again", run = function() return "everything" end },
      } })
      den.command("say", function(text) return "say [" .. text .. "]" end,
        { argument = { name = "text", description = "What to say", required = true } })
      den.command("size", function(size) return "size [" .. size .. "]" end,
        { argument = { name = "size", description = "How big", choices = { "small", "very big", 3 } } })
    ''';

    test('clients get what a command accepts', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('srv', servers)]);
      final reply = core.messages.firstWhere((m) => m['type'] == 'commands');
      core.send({'type': 'commands'});
      final all = {for (final c in ((await reply)['commands'] as List).cast<Map>()) c['name']: c};

      expect(all['srv'], {
        'name': 'srv',
        'description': 'Servers',
        'subcommands': [
          {
            'name': 'on',
            'description': 'Turn a server on',
            'argument': {'name': 'server', 'description': 'A server', 'required': true, 'choices': true},
          },
          {
            'name': 'refresh',
            'description': 'Read one again',
            'argument': {'name': 'what', 'description': 'What to read'},
          },
          {'name': 'refresh all', 'description': 'Read all again'},
        ],
      });
      expect((all['size']!['argument'] as Map)['choices'], true);
    });

    test('den runs the function of the subcommand; the longest name wins', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('srv', servers)]);
      for (final (args, text) in [
        ('', 'all []'),
        ('on docs', 'on docs'),
        ('  on   docs ', 'on docs'),
        ('refresh', 'one []'),
        ('refresh the  lot', 'one [the  lot]'),
        ('refresh  all', 'everything'),
        ('refresh allow', 'one [allow]'),
      ]) {
        expect(await run(core, 'srv', args), text, reason: args);
      }
      expect(await run(core, 'say', 'two\nlines'), 'say [two\nlines]');
      expect(await run(core, 'size', 'very big'), 'size [very big]');
      expect(await run(core, 'size', '3'), 'size [3]');
      expect(await run(core, 'size'), 'size []');
    });

    test('a wrong argument never reaches the extension; the error lists what the command accepts', () async {
      final h = Harness.create();
      final core = await h.core(extensions: [h.extension('srv', servers)]);
      for (final (name, args, problem) in [
        ('srv', 'onn docs', '/srv does not accept "onn docs"; it accepts: on <server>, refresh [what], refresh all'),
        ('srv', 'on', '/srv on needs <server>: docs, time'),
        ('srv', 'on nope', '/srv on does not accept "nope"; it accepts: docs, time'),
        ('srv', 'refresh all now', '/srv refresh all does not accept "now"; it takes no argument'),
        ('say', ' ', '/say needs <text>: What to say'),
        ('size', 'big', '/size does not accept "big"; it accepts: small, very big, 3'),
      ]) {
        final error = core.messages.firstWhere((m) => m['type'] == 'error');
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        core.send({'type': 'command', 'name': name, 'args': args});
        expect((await error)['message'], problem);
        expect((await end)['failed'], true);
      }
    });

    test('a command that declares nothing takes no argument, also one of den', () async {
      final h = Harness.create();
      final ext = h.extension('hello', 'den.command("hello", function(text) return "hi" .. text end)');
      final core = await h.core(extensions: [ext]);
      expect(await run(core, 'hello', ' '), 'hi');
      for (final name in ['hello', 'compact', 'fork', 'new', 'reload', 'jobs', 'claude-code-status']) {
        final error = core.messages.firstWhere((m) => m['type'] == 'error');
        final end = core.messages.firstWhere((m) => m['type'] == 'command_end');
        core.send({'type': 'command', 'name': name, 'args': 'now'});
        expect((await error)['message'], '/$name does not accept "now"; it takes no argument');
        expect((await end)['failed'], true);
      }
    });

    test('a client gets the choices of now, also during a turn', () async {
      final h = Harness.create()
        ..script([
          {
            'tool_calls': [
              {'id': '1', 'name': 'wait', 'input': <String, Object?>{}},
            ],
          },
          {'text': 'Done.'},
        ]);
      final ext = h.extension('srv', '''
        $servers
        local asked = false
        local function choices() asked = true return { "x" } end
        den.command("ask", function() end, { argument = { name = "a", description = "A", choices = choices } })
        den.tool({ name = "wait", run = function()
          while not asked do den.sleep(5) end
          return "asked"
        end })
      ''');
      final core = await h.core(extensions: [ext]);
      expect(await choices(core, 'srv', 'on'), [
        {'value': 'docs', 'description': 'on'},
        {'value': 'time'},
      ]);
      await run(core, 'srv', 'on docs');
      expect((await choices(core, 'srv', 'on')).first, {'value': 'docs', 'description': 'on now'});
      expect((await choices(core, 'size')).last, {'value': '3'});
      expect(await choices(core, 'say'), isEmpty);
      expect(await choices(core, 'nope'), isEmpty);

      final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
      final end = core.messages.firstWhere((m) => m['type'] == 'turn_end');
      core.send({'type': 'prompt', 'text': 'go'});
      await running;
      // The tool ends only after this answer.
      expect(await choices(core, 'ask'), [
        {'value': 'x'},
      ]);
      expect((await end)['text'], 'Done.');
    });

    test('a function of choices that fails gives an error and no choices', () async {
      final h = Harness.create();
      final ext = h.extension('bad', '''
        local function with(choices) return { argument = { name = "a", description = "A", choices = choices } } end
        den.command("broken", function() end, with(function() error("no list today", 0) end))
        den.command("text", function() end, with(function() return "x" end))
      ''');
      final core = await h.core(extensions: [ext]);
      for (final (name, problem) in [('broken', '/broken: no list today'), ('text', '/text: choices must be a list')]) {
        final error = core.messages.firstWhere((m) => m['type'] == 'error');
        expect(await choices(core, name), isEmpty);
        expect((await error)['message'], problem);
      }
    });

    const argument = '{ name = "a", description = "A" }';
    const on = '{ name = "on", description = "On", run = none }';
    for (final (options, problem) in [
      ('"text"', 'the options must be a table'),
      ('{ usage = "x" }', 'the options have an unknown field "usage"; known: argument, description, inline, '),
      ('{ inline = "yes" }', 'inline must be true or false'),
      ('{ argument = $argument, subcommands = { $on } }', 'argument and subcommands exclude each other'),
      ('{ argument = "a" }', 'the argument must be a table'),
      ('{ argument = { description = "A" } }', 'the argument needs a name'),
      ('{ argument = { name = "a" } }', 'the argument needs a description'),
      ('{ argument = { name = "a", description = "A", chioces = {} } }', 'unknown field "chioces"'),
      ('{ argument = { name = "a", description = "A", required = 1 } }', 'required must be true or false'),
      ('{ argument = { name = "a", description = "A", choices = "b" } }', 'choices must be a list'),
      ('{ argument = { name = "a", description = "A", choices = { "" } } }', 'a choice must be a text'),
      ('{ argument = { name = "a", description = "A", choices = { " b" } } }', 'a choice must be a text'),
      ('{ argument = { name = "a", description = "A", choices = { { name = "b" } } } }', 'unknown field "name"'),
      ('{ subcommands = { on = none } }', 'subcommands must be a list'),
      ('{ subcommands = { { name = "on", run = none } } }', 'the subcommand "on" needs a description'),
      ('{ subcommands = { { name = "on", description = "On" } } }', 'the subcommand "on" needs a function run'),
      ('{ subcommands = { { name = "on  x", description = "On", run = none } } }', 'words with one space'),
      ('{ subcommands = { $on, $on } }', 'two subcommands have the name "on"'),
    ]) {
      test('a wrong declaration is an error at the load: $options', () async {
        final h = Harness.create();
        final ext = h.extension('wrong', 'local function none() end\nden.command("x", none, $options)');
        final core = await h.core(extensions: [ext]);
        expect(core.info['warnings'], [allOf(contains('wrong:2: den.command: '), contains(problem))]);
      });
    }
  });
}
