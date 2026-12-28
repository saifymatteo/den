import 'dart:convert';

import 'package:test/test.dart';

import 'support/fake_http.dart';
import 'support/harness.dart';

/// Runs one call of [tool] and returns its tool_result data.
Future<Map> _run(Harness h, String tool, Map<String, Object?> input) async {
  h.enableOptional();
  h.script([
    {
      'tool_calls': [
        {'id': 'w1', 'name': tool, 'input': input},
      ],
    },
    {'text': 'Done.'},
  ]);
  final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'look it up']);
  expect((code, err), (0, ''));
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

const _page = '''
<html><head><title>T</title></head><body><script>var x = "<p>no</p>";</script>
<h1>Den &amp; co</h1><p>A <b>small</b>
room.</p><ul><li>one</li><li>two</li></ul></body></html>''';

void main() {
  test('fetch asks the server and returns the page as markdown', () async {
    final up = await FakeHttp.start({
      '/v1/web/fetch': answer({
        'title': 'Den',
        'content': {'format': 'markdown', 'text': 'A *room*.'},
      }),
    });
    final h = Harness.create()..vars.addAll({'ROUTER_API_BASE': '${up.url}/v1/', 'ROUTER_API_KEY': 'k-1'});

    final result = await _run(h, 'fetch', {'url': 'https://den.example'});

    expect(result['content'], '# Den\n\nA *room*.');
    expect(up.received.single.headers['authorization'], 'Bearer k-1');
    expect(jsonDecode(up.received.single.body), {
      'model': 'exa',
      'url': 'https://den.example',
      'format': 'markdown',
      'max_characters': 10000,
    });
  });

  test('without a server fetch reads the page itself, and there is no search', () async {
    final site = await FakeHttp.start();
    site.routes['/page'] = answer(_page);
    final h = Harness.create();

    final result = await _run(h, 'fetch', {'url': '${site.url}/page', 'format': 'html'});
    expect(result['content'], _page);

    final other = Harness.create();
    expect((await _run(other, 'search', {'query': 'den'}))['content'], 'unknown tool "search"');
  });

  test('when the server fails, fetch reads the page itself and says so', () async {
    final up = await FakeHttp.start({'/v1/web/fetch': answer('down', status: 503)});
    final site = await FakeHttp.start({'/page': answer(_page)});
    site.html.add('/page');
    final h = Harness.create()..vars['ROUTER_API_BASE'] = '${up.url}/v1';

    final result = await _run(h, 'fetch', {'url': '${site.url}/page'});

    expect(
      result['content'],
      '[the fetch server failed: status 503: down; read directly]\n\nDen & co\n\nA small room.\n\n- one\n- two',
    );
  });

  test('fetch reports the error of a page', () async {
    final site = await FakeHttp.start();

    final result = await _run(Harness.create(), 'fetch', {'url': '${site.url}/gone'});

    expect(result, {'id': 'w1', 'content': 'fetch: status 404', 'is_error': true});
  });

  test('search lists title, URL, date and snippet', () async {
    final up = await FakeHttp.start({
      '/v1/search': answer({
        'results': [
          {
            'title': 'Den',
            'url': 'https://den.example',
            'published_at': '2026-12-01T10:00:00Z',
            'snippet': 'A\n room.',
          },
          {'title': null, 'url': 'https://two.example', 'snippet': null},
        ],
      }),
    });
    final h = Harness.create()..vars['ROUTER_API_BASE'] = '${up.url}/v1';

    final result = await _run(h, 'search', {'query': 'den', 'max_results': 50});

    expect(
      result['content'],
      '1. Den\n   https://den.example\n   2026-12-01\n   A room.\n\n2. https://two.example\n   https://two.example',
    );
    expect((jsonDecode(up.received.single.body) as Map)['max_results'], 10);
  });

  test('a server that echoes the key does not bring it into the result', () async {
    final up = await FakeHttp.start({'/v1/search': answer('bad key k-secret-1', status: 401)});
    final h = Harness.create()..vars.addAll({'ROUTER_API_BASE': '${up.url}/v1', 'ROUTER_API_KEY': 'k-secret-1'});

    final result = await _run(h, 'search', {'query': 'den'});

    // `redact` masks variables too; the extension's own mark shows that it came first.
    expect(result['content'], 'search: status 401: bad key [redacted]');
  });
}
