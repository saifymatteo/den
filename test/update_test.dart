import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('--version prints the version', () async {
    final (code, version, _) = await Harness.create().cli(['--version']);
    expect(code, 0);
    expect(version, startsWith('den '));
  });
}
