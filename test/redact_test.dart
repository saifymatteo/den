import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

const _token = 'tok-9f8e7d6c5b4a3210';
const _github = 'ghp_0123456789abcdefghijABCDEFGHIJ012345';
const _anthropic = 'sk-ant-oat01-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789';

/// A tool `emit` that streams each string of `input.chunks` as output, then
/// returns them joined: a tool that prints what it is given, on every OS.
const _emitTool = '''
den.tool({
  name = "emit",
  description = "streams chunks",
  parameters = { type = "object" },
  run = function(input, call)
    for _, chunk in ipairs(input.chunks) do call.output(chunk) end
    return table.concat(input.chunks)
  end,
})
''';

/// Runs one `emit` call with [chunks] and returns the client messages.
Future<List<Map<String, Object?>>> _emit(Harness h, List<String> chunks, {Map<String, String> env = const {}}) async {
  h.script([
    {
      'tool_calls': [
        {
          'id': 'e1',
          'name': 'emit',
          'input': {'chunks': chunks},
        },
      ],
    },
    {'text': 'Done.'},
  ]);
  final core = await h.core(extensions: [h.extension('emitter', _emitTool)], env: env);
  return prompt(core, 'go');
}

String _streamed(List<Map<String, Object?>> seen) =>
    [for (final m in seen.where((m) => m['type'] == 'tool_output')) m['text']].join();

Map<String, Object?> _result(List<Map<String, Object?>> seen) => seen.singleWhere((m) => m['type'] == 'tool_result');

void main() {
  test('a value of a secret-named variable is masked in the result, the stream and the log', () async {
    final h = Harness.create();
    final seen = await _emit(h, ['key: $_token\n'], env: {'MY_API_TOKEN': _token});

    expect(_result(seen)['content'], 'key: [redacted:MY_API_TOKEN]\n');
    expect(_streamed(seen), 'key: [redacted:MY_API_TOKEN]\n');
    // The tool's input holds the secret: only results and output are masked, as in pi-redact.
    final results = h.entries.where((e) => e['type'] == 'tool_result');
    expect(jsonEncode(results.toList()), allOf(contains('[redacted:MY_API_TOKEN]'), isNot(contains(_token))));
  });

  test('a secret from the .env file of the data dir is masked too', () async {
    final h = Harness.create();
    File('${h.dataDir}/.env').writeAsStringSync('CLAUDE_CODE_OAUTH_TOKEN=$_token\n');
    final seen = await _emit(h, ['env: $_token']);

    expect(_result(seen)['content'], 'env: [redacted:CLAUDE_CODE_OAUTH_TOKEN]');
  });

  test('known token formats are masked without a variable', () async {
    final h = Harness.create();
    final seen = await _emit(h, ['gh $_github\nclaude $_anthropic\nAuthorization: Bearer abcdefghijklmnop1234\n']);

    expect(
      _result(seen)['content'],
      'gh [redacted:GitHub token]\nclaude [redacted:Anthropic key]\nAuthorization: Bearer [redacted:bearer token]\n',
    );
  });

  test('paths, short values and other variables stay as they are', () async {
    final h = Harness.create();
    final text = 'sock /run/user/1000/keyring/ssh pass abc123 user matteo sk-short\n';
    final seen = await _emit(
      h,
      [text],
      env: {'SSH_AUTH_SOCK': '/run/user/1000/keyring/ssh', 'DB_PASS': 'abc123', 'USER_NAME': 'matteo'},
    );

    expect(_result(seen)['content'], text);
  });

  test('a secret split across two chunks never streams; complete lines stream before the result', () async {
    final h = Harness.create();
    final seen = await _emit(
      h,
      ['first line\nkey: ${_token.substring(0, 6)}', '${_token.substring(6)} end\n'],
      env: {'MY_API_TOKEN': _token},
    );

    final outputs = [for (final m in seen.where((m) => m['type'] == 'tool_output')) m['text']];
    expect(outputs.first, 'first line\n');
    expect(_streamed(seen), 'first line\nkey: [redacted:MY_API_TOKEN] end\n');
    final shown = seen.where((m) => m['type'] == 'tool_output' || m['type'] == 'tool_result');
    expect(jsonEncode(shown.toList()), isNot(contains(_token.substring(0, 6))));
  });

  test('a private key block is held while it streams and masked whole', () async {
    final h = Harness.create();
    final seen = await _emit(h, [
      'before\n-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXk\n',
      'AAAAtail\n-----END OPENSSH PRIVATE KEY-----\nafter\n',
    ]);

    expect(_streamed(seen), 'before\n[redacted:private key]\nafter\n');
    expect(_result(seen)['content'], 'before\n[redacted:private key]\nafter\n');
  });

  test('a progress bar streams: a carriage return ends a line too', () async {
    final h = Harness.create();
    final seen = await _emit(h, ['10%\r', '20%\r']);

    expect([for (final m in seen.where((m) => m['type'] == 'tool_output')) m['text']], ['10%\r', '20%\r']);
  });

  test('a partial last line that never ends shows only in the result', () async {
    final h = Harness.create();
    final seen = await _emit(h, ['done\npartial $_token'], env: {'MY_API_TOKEN': _token});

    expect(_streamed(seen), 'done\n');
    expect(_result(seen)['content'], 'done\npartial [redacted:MY_API_TOKEN]');
  });
}
