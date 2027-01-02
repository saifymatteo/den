import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'inner_calls_tui_test.dart' show lines;
import 'support/harness.dart';
import 'tui_test.dart' show ctrlO, pumpTui, submit;

/// A reply with a call of [name] for each of [inputs], then one without.
List<Map<String, Object?>> callsOf(String name, List<Map<String, Object?>> inputs) => [
  {
    'tool_calls': [
      for (final (i, input) in inputs.indexed) {'id': 'c$i', 'name': name, 'input': input},
    ],
  },
  {'text': 'Done.'},
];

void main() {
  test('a tool that names nothing shows its first text argument, and JSON only without one', () async {
    final h = Harness.create()
      ..script(
        callsOf('plain', [
          {'count': 2, 'empty': ' ', 'query': '\n first line\nsecond', 'other': 'x'},
          {'count': 2, 'tags': <Object?>['a']},
          {'query': 'a\u001b[31mb'},
        ]),
      );
    final core = await h.core(extensions: [h.extension('plain', 'den.tool({ name = "plain", run = function() end })')]);

    await testNocterm('plain', (tester) async {
      await pumpTui(tester, core);
      await submit(tester, core, 'go');
      expect(lines(tester, 'alled 3 tools'), hasLength(1));
      await ctrlO(tester);
      expect(lines(tester, '✓ plain').map((line) => line.split('✓ ').last), [
        'plain first line',
        'plain {"count":2,"tags":["a"]}',
        'plain a [31mb',
      ]);
    });
  });
}
