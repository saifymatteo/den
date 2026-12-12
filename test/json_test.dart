import 'package:test/test.dart';

import 'capabilities_test.dart' show call, toolResults;
import 'core_test.dart' show prompt;
import 'support/harness.dart';

/// Runs [body] (Lua, may `return` a string) as the tool `t` in a fresh den
/// state and returns its result.
Future<String> runLua(String body) async {
  final h = Harness.create()
    ..script([
      {
        'tool_calls': [call('c1', 't')],
      },
      {'text': 'Done.'},
    ]);
  final ext = h.extension('jsont', 'den.tool({ name = "t", description = "", run = function()\n$body\nend })');
  final core = await h.core(extensions: [ext]);
  await prompt(core, 'go');
  return toolResults(h).single['content'] as String;
}

String roundTrip(String json) =>
    '''
  local s = [==[$json]==]
  return den.json.encode(den.json.decode(s))
''';

void main() {
  test('a decoded text encodes back to the same bytes: 20+ keys, empty containers, nulls', () async {
    final keys = [for (var i = 0; i < 30; i++) '"k${(i * 7919) % 101}":$i'].join(',');
    final text =
        '{$keys,"a":[],"o":{},"n":null,"arr":[null,1,[],{},[null]],'
        '"nest":{"z":[],"y":{"x":null,"b":[{}]},"a":1.5},"s":"q\\"\\né","t":true,"f":false}';
    expect(await runLua(roundTrip(text)), text);
    expect(await runLua(roundTrip(' { "a" : [ ] , "b" : null } ')), '{"a":[],"b":null}');
  });

  test('two Lua states encode the same decoded value to the same bytes', () async {
    final keys = [for (var i = 0; i < 40; i++) '"key_${(i * 37) % 41}":{"v$i":[],"w":null}'].join(',');
    final body = roundTrip('{$keys}');
    expect(await runLua(body), await runLua(body));
    expect(await runLua(body), '{$keys}');
  });

  test(
    'keys added in Lua encode after the original ones, sorted; a removed key disappears; t.key still reads',
    () async {
      final out = await runLua('''
      local t = den.json.decode([==[{"b":1,"a":2,"c":{"x":1},"d":3}]==])
      assert(t.a == 2 and t.c.x == 1)
      t.a = nil
      t.zz = 9
      t.aa = 8
      t.b = 5
      return den.json.encode(t) .. " " .. den.json.encode({ k = 1 }) .. " " .. den.json.encode({})
    ''');
      expect(out, '{"b":5,"c":{"x":1},"d":3,"aa":8,"zz":9} {"k":1} {}');
    },
  );

  test('a null member reads as nil, as before, and still encodes back in place', () async {
    final out = await runLua('''
      local t = den.json.decode([==[{"a":null,"b":1,"c":[null]}]==])
      assert(t.a == nil and t.c[1] == den.json.null)
      local first = den.json.encode(t)
      t.a = 2
      return first .. " " .. den.json.encode(t)
    ''');
    expect(out, '{"a":null,"b":1,"c":[null]} {"a":2,"b":1,"c":[null]}');
  });

  test('a key removed then added again keeps its place', () async {
    final out = await runLua('''
      local t = den.json.decode([==[{"a":1,"b":2}]==])
      t.a = nil
      t.a = 3
      return den.json.encode(t)
    ''');
    expect(out, '{"a":3,"b":2}');
  });

  test('decode plus encode of a 4 MB body fits the instruction budget and memory cap', () async {
    final sw = Stopwatch()..start();
    final out = await runLua('''
      local item = '{"type":"text","text":"' .. string.rep("x", 200) .. '","cache":null,"tags":[],"meta":{"b":1,"a":2}}'
      local parts = {}
      for i = 1, 17000 do parts[i] = item end
      local s = '{"messages":[' .. table.concat(parts, ",") .. ']}'
      local back = den.json.encode(den.json.decode(s))
      return (#s >= 4000000 and back == s) and "same " .. #s or "differs"
    ''');
    sw.stop();
    // ignore: avoid_print
    print('4 MB decode+encode round trip: ${sw.elapsedMilliseconds} ms (whole tool call)');
    expect(out, startsWith('same '));
  });
}
