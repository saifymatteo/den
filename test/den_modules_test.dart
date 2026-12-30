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

  group('den.frontmatter', () {
    test('reads plain, quoted and block values, and the text after them', () async {
      expect(
        await lua(r'''
          local text = [[
---
name: tdd  # by hand
url: http://x/#top
double: "say \"hi\" # now"
single: 'it''s'
long: one
  two
folded: >-
  Issue # 1

  and "more"
block: |
  a
  b
empty:
my-key_2: true
---
Body.
---
End.
]]
          local out = {}
          for _, source in ipairs({ text, (text:gsub("\n", "\r\n")) }) do
            local fields, body = require("den.frontmatter").parse(source)
            for _, key in ipairs({ "name", "url", "double", "single", "long", "folded", "block", "empty", "my-key_2" }) do
              out[#out + 1] = key .. "=" .. fields[key]
            end
            out[#out + 1] = body
          end
          return table.concat(out, "\n")
        '''),
        List.filled(
          2,
          'name=tdd\nurl=http://x/#top\ndouble=say "hi" # now\nsingle=it\'s\nlong=one two\n'
          'folded=Issue # 1 and "more"\nblock=a b\nempty=\nmy-key_2=true\nBody.\n---\nEnd.\n',
        ).join('\n'),
      );
    });

    test('gives nil for a text without it', () async {
      expect(
        await lua(r'''
          local parse = require("den.frontmatter").parse
          return tostring(parse("Body.")) .. tostring(parse("---\nname: x\n")) .. tostring(parse("\n---\na: b\n---\n"))
        '''),
        'nilnilnil',
      );
    });
  });

  group('den.text', () {
    test('cuts at a whole character and keeps a complete one at the cut', () async {
      // The characters of "aé€😀b" have 1, 2, 3, 4 and 1 bytes.
      expect(
        await lua(r'''
          local text = require("den.text")
          local out = {}
          for _, cut in ipairs({ text.head, text.tail }) do
            local row = {}
            for max = 0, 12 do row[#row + 1] = cut("aé€😀b", max) end
            out[#out + 1] = table.concat(row, ",")
          end
          return table.concat(out, "\n")
        '''),
        ',a,a,aé,aé,aé,aé€,aé€,aé€,aé€,aé€😀,aé€😀b,aé€😀b\n'
        ',b,b,b,b,😀b,😀b,😀b,€😀b,€😀b,é€😀b,aé€😀b,aé€😀b',
      );
    });

    test('counts characters', () async {
      expect(
        await lua(r'''
          local chars, row = require("den.text").chars, {}
          for n = 0, 6 do row[#row + 1] = chars("aé€😀b", n) end
          return table.concat(row, ",") .. "," .. chars("", 3)
        '''),
        ',a,aé,aé€,aé€😀,aé€😀b,aé€😀b,',
      );
    });

    test('bytes that are no UTF-8 give no error', () async {
      expect(
        await lua(r'''
          local text = require("den.text")
          local bad = ("\x80"):rep(9)
          return #text.head(bad, 1) .. " " .. #text.head(bad, 5) .. " " .. #text.tail(bad, 5) .. " " .. #text.chars(bad, 2)
        '''),
        '0 0 0 9',
      );
    });
  });

  group('den.mask', () {
    test('hides each secret everywhere, as plain text; an empty one hides nothing', () async {
      expect(
        await lua(r'''
          local hide = require("den.mask").hide
          return hide("a.b, a.b and axb; k%1", { "", "a.b", "k%1" }) .. "\n" .. hide("plain", {})
            .. "\n" .. hide("key=k1", { "k1" }, "[%1]")
        '''),
        '[redacted], [redacted] and axb; [redacted]\nplain\nkey=[%1]',
      );
    });

    test('a secret inside a longer one leaves no part of it, and the list stays as it is', () async {
      expect(
        await lua(r'''
          local secrets = { "abc", "abc-def" }
          return require("den.mask").hide("abc-def abc", secrets) .. " " .. secrets[1]
        '''),
        '[redacted] [redacted] abc',
      );
    });

    test('a secret that is part of the mark ends', () async {
      expect(await lua('return require("den.mask").hide("red", { "red" })'), '[redacted]');
    });
  });
}
