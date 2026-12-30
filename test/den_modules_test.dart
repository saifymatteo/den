import 'package:test/test.dart';

import 'modules_test.dart' show run;
import 'support/harness.dart';

/// Runs [body] as a command of an extension without capabilities and returns its text.
Future<Object?> lua(String body) async {
  final h = Harness.create();
  final dir = h.extension('mine', 'den.command("go", function()\n$body\nend)');
  return run(await h.core(extensions: [dir]), 'go');
}

void main() {
  group('den.sse', () {
    test('reads LF and CRLF streams, split at any byte', () async {
      expect(
        await lua(r'''
          local sse = require("den.sse")
          local stream = ": hello\nevent: a\ndata: one é\nid: 1\n\ndata:two\ndata:  2\n\nevent: b\n\ndata: [DONE]\n\n"
          local function read(...)
            local reader, seen = sse.reader(), {}
            for _, chunk in ipairs({ ... }) do
              for _, data in ipairs(reader(chunk)) do seen[#seen + 1] = data end
            end
            return table.concat(seen, "|")
          end
          local results = {}
          for _, text in ipairs({ stream, (stream:gsub("\n", "\r\n")) }) do
            for i = 0, #text do results[read(text:sub(1, i), text:sub(i + 1))] = true end
            local bytes = {}
            for i = 1, #text do bytes[i] = text:sub(i, i) end
            results[read(table.unpack(bytes))] = true
          end
          local out = {}
          for result in pairs(results) do out[#out + 1] = result end
          return table.concat(out, "\n---\n")
        '''),
        'one é|two\n 2|[DONE]',
      );
    });

    test('gives an event only when it is complete', () async {
      expect(
        await lua(r'''
          local reader = require("den.sse").reader()
          local first, second = reader("data: a\n\ndata: b\n"), reader("\n")
          return #first .. first[1] .. #second .. second[1]
        '''),
        '1a1b',
      );
    });
  });
}
