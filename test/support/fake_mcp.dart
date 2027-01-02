// A fake MCP server for tests, on stdin and stdout, or over HTTP through [FakeMcp.answer]. Compiled
// and run with a mode: `modern`, `legacy`, `silent` (legacy; ignores an unknown first message) or
// `strict` (legacy; exits on one). It appends each message it gets to the file in FAKE_MCP_LOG.
import 'dart:convert';
import 'dart:io';

const modernVersion = '2026-07-28';

class FakeMcp {
  FakeMcp(this.mode);
  final String mode;
  var _initialized = false;
  var extraTool = false;

  /// The answer to [message], or null when there is none.
  Map<String, Object?>? answer(Map<String, Object?> message) {
    final id = message['id'];
    final params = message['params'] as Map? ?? const {};
    if (id == null) return null;
    Map<String, Object?> ok(Map<String, Object?> result) => {'jsonrpc': '2.0', 'id': id, 'result': result};
    Map<String, Object?> error(int code, String text) => {
      'jsonrpc': '2.0',
      'id': id,
      'error': {'code': code, 'message': text},
    };
    if (mode == 'modern') {
      if ((params['_meta'] as Map?)?['io.modelcontextprotocol/protocolVersion'] != modernVersion) {
        return error(-32602, 'no version in _meta');
      }
      if (message['method'] == 'server/discover') {
        return ok({
          'resultType': 'complete',
          'supportedVersions': [modernVersion],
          'capabilities': {'tools': <String, Object?>{}},
        });
      }
    } else if (message['method'] == 'initialize') {
      _initialized = true;
      return ok({'protocolVersion': '2025-06-18', 'capabilities': <String, Object?>{}});
    } else if (!_initialized) {
      return error(-32602, 'not initialized');
    }
    switch (message['method']) {
      case 'tools/list':
        // Two pages; an empty cursor is a valid one.
        if (params['cursor'] == null) {
          return ok({
            'tools': [_tool('echo')],
            'nextCursor': '',
          });
        }
        return ok({
          'tools': [
            _tool('env'),
            _tool('hang'),
            _tool('crash'),
            _tool('a.name-that-is-much-longer-than-any-provider-would-accept'),
            if (extraTool) _tool('extra'),
          ],
        });
      case 'tools/call':
        final input = params['arguments'] as Map;
        switch (params['name']) {
          case 'env':
            return _text(ok, '${Platform.environment['SECRET']} ${Directory.current.path}');
          case 'hang':
            return null;
          case 'crash':
            stderr.writeln('crashed on request');
            exit(3);
          case 'echo' when '${input['text']}'.startsWith('big '):
            // JSON of that many bytes.
            final size = int.parse('${input['text']}'.substring(4));
            return _text(ok, jsonEncode({'data': 'x' * (size - 11)}));
          case 'echo' when input['text'] == 'bad':
            return ok({
              'isError': true,
              'content': [
                {'type': 'text', 'text': 'bad text'},
              ],
            });
          default:
            return ok({
              'content': [
                {'type': 'text', 'text': '${params['name']}: ${input['text']}'},
                {'type': 'image', 'data': 'AAAA', 'mimeType': 'image/png'},
              ],
            });
        }
    }
    return error(-32601, 'unknown method');
  }

  static Map<String, Object?> _text(Map<String, Object?> Function(Map<String, Object?>) ok, String text) => ok({
    'content': [
      {'type': 'text', 'text': text},
    ],
  });

  static Map<String, Object?> _tool(String name) => {
    'name': name,
    'description': 'The $name tool',
    'inputSchema': {
      'type': 'object',
      'properties': {
        'text': {'type': 'string', 'x-mcp-header': 'Text'},
      },
      'required': ['text'],
    },
  };
}

Future<void> main(List<String> args) async {
  final fake = FakeMcp(args.single);
  final log = Platform.environment['FAKE_MCP_LOG'];
  var first = true;
  // The answers to calls with the text `hold`, which wait for the answer to the next message.
  final held = <Object?>[];
  stdout.writeln('this line is no message');
  await for (final line in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (log != null) File(log).writeAsStringSync('$line\n', mode: FileMode.append);
    final message = jsonDecode(line) as Map<String, Object?>;
    final odd = first && message['method'] != 'initialize';
    first = false;
    if (odd && fake.mode == 'strict') {
      stderr.writeln('expected initialize');
      exit(1);
    }
    if (odd && fake.mode == 'silent') continue;
    final answer = fake.answer(message);
    final arguments = (message['params'] as Map?)?['arguments'];
    if (arguments case {'text': 'hold'}) {
      held.add(answer);
      continue;
    }
    for (final ready in [?answer, ...held]) {
      stdout.writeln(jsonEncode(ready));
    }
    held.clear();
    if (arguments case {'text': 'grow'}) {
      fake.extraTool = true;
      stdout.writeln(jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/tools/list_changed'}));
    }
  }
  if (log != null) File(log).writeAsStringSync('"closed"\n', mode: FileMode.append);
}
