import 'package:test/test.dart';

import 'den_test_test.dart' show denTest;

void main() {
  test('the den modules pass their Lua tests in test/den_modules/test/', () async {
    final (code, out, err) = await denTest('test/den_modules');
    expect(code, 0, reason: '$out$err');
    for (final module in ['frontmatter', 'mask', 'paths', 'sse', 'text']) {
      expect(out, contains('den-modules/test/${module}_test.lua'));
    }
  }, timeout: const Timeout.factor(3));
}
