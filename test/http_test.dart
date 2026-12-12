import 'dart:convert';

import 'package:test/test.dart';

import 'capabilities_test.dart' show call, toolResults;
import 'core_test.dart' show prompt;
import 'support/fake_http.dart';
import 'support/harness.dart';

/// An extension with one tool `fetch` that runs den.http with the tool input
/// and returns `status body`, or `error: <message>` when den.http raises.
String fetchExtension(Harness h, {List<String> capabilities = const ['http']}) => h.extension('fetcher', '''
  den.tool({ name = "fetch", description = "", run = function(input)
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
            call('c1', 'fetch', {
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
            call('c1', 'fetch', {'url': '${server.url}/slow', 'timeout': 100}),
            call('c2', 'fetch', {'url': 'http://127.0.0.1:1/x', 'timeout': 2000}),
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

    expect(seen.last, {'type': 'turn_end', 'text': 'Done.'});
    final results = toolResults(h).map((r) => r['content']).toList();
    expect(results[0], allOf(startsWith('error: '), contains('timed out after 100 ms')));
    // Windows retries a closed port until the timeout instead of refusing it at once.
    expect(results[1], allOf(startsWith('error: '), contains('den.http: GET http://127.0.0.1:1/x')));
    expect(results[2], contains('needs the "http" capability'));
  });
}
