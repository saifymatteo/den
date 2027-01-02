import 'dart:convert';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'inner_calls_test.dart' show resultOfOuter, script;
import 'support/harness.dart';

/// Answers each prompt with the names of the tools in the request.
const namesProvider = '''
  den.provider({ name = "names", context_window = 100000, stream = function(request, emit)
    local names = {}
    for i, tool in ipairs(request.tools) do names[i] = tool.name end
    emit({ type = "text", text = table.concat(names, " ") })
  end })
''';

const _docs = '''
  den.tool({ name = "docs_search", description = "Search", deferred = "docs", run = function() return "found" end })
  den.tool({ name = "plain", run = function() return "plain" end })
''';

/// A tool `outer` that finds deferred tools, and runs the Lua [body].
String finder([String body = '']) =>
    'den.tool({ name = "outer", finds_deferred = true, run = function(input, call)\n$body\nend })\n';

void main() {
  test('a deferred tool is in the request only while no tool finds it', () async {
    final h = Harness.create(context: false);
    final names = h.extension('names', namesProvider);
    final docs = h.extension('docs', _docs);
    Future<Object?> offered(List<String> extensions) async {
      final core = await h.core(extensions: [names, docs, ...extensions], provider: 'names');
      return (await prompt(core, 'go')).last['text'];
    }

    expect(await offered([]), 'bash docs_search edit plain read write');
    expect(await offered([h.extension('finder', finder())]), 'bash edit outer plain read write');
  });

  test('--tools without the finder shows the deferred tools that it names', () async {
    final h = Harness.create(context: false);
    final extensions = [
      for (final dir in [
        h.extension('names', namesProvider),
        h.extension('docs', _docs),
        h.extension('finder', finder()),
      ]) ...['-e', dir],
    ];
    Future<String> offered(String tools) async {
      final (code, out, err) = await h.cli([...extensions, '--provider', 'names', '--tools', tools, '-p', 'go']);
      expect((code, err), (0, ''));
      return out.trim();
    }

    expect(await offered('read,docs_search'), 'docs_search read');
    expect(await offered('read,docs_search,outer'), 'outer read');
  });

  test('a deferred tool can be called, and den.tools tells its group', () async {
    final h = Harness.create(context: false)..script(script);
    final core = await h.core(
      extensions: [
        h.extension('docs', _docs),
        h.extension(
          'finder',
          finder('''
            local seen = {}
            for _, tool in ipairs(den.tools()) do
              if tool.deferred or tool.finds_deferred then
                seen[#seen + 1] = tool.name .. ":" .. tostring(tool.deferred) .. ":" .. tostring(tool.finds_deferred)
              end
            end
            return call.run("docs_search").content .. " " .. table.concat(seen, " ")
          '''),
          capabilities: ['tools'],
        ),
      ],
    );
    await prompt(core, 'go');
    expect(resultOfOuter(h)['content'], 'found docs_search:docs:nil outer:nil:true');
  });

  test('/context has the tools of the request', () async {
    final h = Harness.create(context: false);
    final core = await h.core(extensions: [h.extension('docs', _docs), h.extension('finder', finder())]);
    final context = core.messages.firstWhere((m) => m['type'] == 'context');
    core.send({'type': 'context'});
    final titles = [for (final part in (await context)['parts'] as List) (part as Map)['title']];
    expect(titles, containsAll(['tools · docs (1)', 'tools · finder (1)']));
  });

  test('den.deferred_tools waits for the handlers of its event, and has their notes', () async {
    final h = Harness.create(context: false)..script(script);
    final core = await h.core(
      extensions: [
        h.extension('docs', '''
          den.on("deferred_tools", function(event)
            den.sleep(20)
            den.tool({ name = "late", deferred = "docs", run = function() end })
            den.tool({ name = "other", deferred = "web", run = function() end })
            return "asked for " .. tostring(event.group)
          end)
        '''),
        h.extension(
          'finder',
          finder('''
            local list, notes = den.deferred_tools("docs")
            local all = den.deferred_tools()
            return den.json.encode({ #list, list[1].name, notes, #all })
          '''),
        ),
      ],
    );
    await prompt(core, 'go');
    expect(jsonDecode('${resultOfOuter(h)['content']}'), [
      1,
      'late',
      ['asked for docs'],
      2,
    ]);
  });

  test('a tool knows whether the model or another tool calls it', () async {
    final h = Harness.create(context: false)
      ..script([
        {
          'tool_calls': [
            {'id': 'c1', 'name': 'outer', 'input': <String, Object?>{}},
            {'id': 'c2', 'name': 'who', 'input': <String, Object?>{}},
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core(
      extensions: [
        h.extension('who', 'den.tool({ name = "who", run = function(_, call) return tostring(call.parent) end })'),
        h.extension('finder', finder('return call.run("who").content'), capabilities: ['tools']),
      ],
    );
    await prompt(core, 'go');
    final results = h.entries.where((e) => e['type'] == 'tool_result').map((e) => (e['data'] as Map)['content']);
    expect(results, ['c1', 'nil']);
  });

  test('session_start has the names of --tools', () async {
    final h = Harness.create(context: false);
    final watch = h.extension('watch', '''
      local tools
      den.on("session_start", function(event) tools = event.tools end)
      den.command("given", function() return den.json.encode({ tools = tools }) end)
    ''');
    Future<String> given(List<String> args) async =>
        (await h.cli(['-e', watch, '--provider', 'echo', ...args, '-p', '/given'])).$2.trim();
    expect(await given(['--tools', 'read,bash']), '{"tools":["read","bash"]}');
    expect(await given([]), '{}');
  });
}
