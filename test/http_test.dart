import 'dart:convert';

import 'package:test/test.dart';

import 'capabilities_test.dart' show call, toolResults;
import 'core_test.dart' show prompt;
import 'proc_test.dart' show runTool;
import 'support/fake_http.dart';
import 'support/harness.dart';

/// An extension with one tool `get` that runs den.http with the tool input
/// and returns `status body`, or `error: <message>` when den.http raises.
String fetchExtension(Harness h, {List<String> capabilities = const ['http']}) => h.extension('fetcher', '''
  den.tool({ name = "get", description = "", run = function(input)
    local ok, res = pcall(den.http, input)
    if not ok then return "error: " .. tostring(res) end
    return res.status .. " " .. res.body
  end })
''', capabilities: capabilities);

void main() {
  test('den.http sends method, headers and a JSON body, and returns status and body text', () async {
    final server = await FakeHttp.start({
      '/echo': answer({'ok': true}, status: 201),
    });
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            call('c1', 'get', {
              'method': 'POST',
              'url': '${server.url}/echo',
              'headers': {'Authorization': 'Bearer abc'},
              'body': {'query': 'why?'},
              'timeout': 5000,
            }),
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core(extensions: [fetchExtension(h)]);

    await prompt(core, 'go');

    expect(toolResults(h).single['content'], '201 {"ok":true}');
    final request = server.received.single;
    expect(request.method, 'POST');
    expect(request.path, '/echo');
    expect(request.headers['authorization'], 'Bearer abc');
    expect(request.headers['content-type'], startsWith('application/json'));
    expect(jsonDecode(request.body), {'query': 'why?'});
  });

  test('den.http raises a Lua error on a timeout, a refused connection, or without the http capability', () async {
    final server = await FakeHttp.start({'/slow': answer('late', delay: const Duration(seconds: 2))});
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            call('c1', 'get', {'url': '${server.url}/slow', 'timeout': 100}),
            call('c2', 'get', {'url': 'http://127.0.0.1:1/x', 'timeout': 2000}),
          ],
        },
        {
          'tool_calls': [
            call('c3', 'nocap', {'url': '${server.url}/slow'}),
          ],
        },
        {'text': 'Done.'},
      ]);
    final nocap = h.extension('nocap', '''
      den.tool({ name = "nocap", description = "", run = function(input)
        local ok, err = pcall(den.http, input)
        return tostring(err)
      end })
    ''');
    final core = await h.core(extensions: [fetchExtension(h), nocap]);

    final seen = await prompt(core, 'go');

    expect(seen.last, {'type': 'turn_end', 'text': 'Done.', 'stop_reason': 'end_turn'});
    final results = toolResults(h).map((r) => r['content']).toList();
    expect(results[0], allOf(startsWith('error: '), contains('timed out after 100 ms')));
    // Windows retries a closed port until the timeout instead of refusing it at once.
    expect(results[1], allOf(startsWith('error: '), contains('den.http: GET http://127.0.0.1:1/x')));
    expect(results[2], contains('needs the "http" capability'));
  });

  test('idle_timeout ends a stream that gives no data, and not one that is only long', () async {
    final h = Harness.create();
    final ext = h.extension(
      'slow',
      '''
      local function read(pieces, pause, options)
        local server = den.http.serve({ handler = function(request)
          request:respond({ status = 200 })
          for i = 1, pieces do
            den.sleep(pause)
            if not pcall(request.write, request, "x") then return end
          end
        end })
        options.url = server.url .. "/"
        local ok, result = pcall(function()
          local response, text = den.http.open(options), ""
          for piece in function() return response:read() end do text = text .. piece end
          return text
        end)
        server:close()
        return ok and result or result:match("timed out.*") or result
      end
      den.tool({ name = "slow", run = function()
        return table.concat({
          read(12, 100, { idle_timeout = 800 }),
          read(12, 100, { timeout = 800 }),
          read(1, 3000, { idle_timeout = 300 }),
          read(1, 1, { timeout = 1, idle_timeout = 1 }),
        }, "|")
      end })
    ''',
      capabilities: ['http', 'http.serve'],
    );

    final results = '${(await runTool(h, [ext], 'slow'))['content']}'.split('|');
    expect(results.take(3), ['x' * 12, 'timed out after 800 ms', 'timed out after 300 ms']);
    expect(results.last, endsWith('use timeout or idle_timeout, not both'));
  });

  test('an extension cannot read or close a stream that another extension opened', () async {
    final server = await FakeHttp.start({'/a': answer('secret of a'), '/b': answer('b')});
    final h = Harness.create()
      ..script([
        {
          'tool_calls': [
            call('c1', 'open', {'url': '${server.url}/a'}),
          ],
        },
        {
          'tool_calls': [
            call('c2', 'steal', {'url': '${server.url}/b'}),
          ],
        },
        {
          'tool_calls': [call('c3', 'drain')],
        },
        {'text': 'Done.'},
      ]);
    final owner = h.extension(
      'owner',
      '''
      local held
      den.tool({ name = "open", description = "", run = function(input)
        held = den.http.open(input)
        return "opened"
      end })
      den.tool({ name = "drain", description = "", run = function()
        local out = {}
        for chunk in function() return held:read() end do out[#out + 1] = chunk end
        return table.concat(out)
      end })
    ''',
      capabilities: ['http'],
    );
    // The thief opens its own stream, then points it at every lower id.
    final thief = h.extension(
      'thief',
      '''
      den.tool({ name = "steal", description = "", run = function(input)
        local r = den.http.open(input)
        local own, out = r.id, {}
        for id = 1, own - 1 do
          r.id = id
          for _, op in ipairs({ r.read, r.close }) do
            local ok, err = pcall(op, r)
            out[#out + 1] = tostring(ok) .. " " .. tostring(err)
          end
        end
        return table.concat(out, "|")
      end })
    ''',
      capabilities: ['http'],
    );
    final core = await h.core(extensions: [owner, thief]);

    await prompt(core, 'go');

    final results = toolResults(h).map((r) => r['content']).toList();
    expect(results[1], isNot(contains('secret of a')));
    final attempts = (results[1] as String).split('|');
    expect(attempts, isNotEmpty);
    // A foreign read raises as for a missing id; a foreign close does nothing, as for a closed one.
    for (var i = 0; i < attempts.length; i += 2) {
      expect(attempts[i], allOf(startsWith('false '), contains('den.http: no open')));
      expect(attempts[i + 1], 'true nil');
    }
    expect(results[2], 'secret of a');
  });
}
