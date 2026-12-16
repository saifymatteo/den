import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('an extension cannot register the core command name', () async {
    final h = Harness.create();
    final ext = h.extension('dup', 'den.command("name", function() return "x" end)');

    await expectLater(
      h.core(extensions: [ext]),
      throwsA(predicate((e) => '$e'.contains('command "name" already exists'))),
    );
  });
}
