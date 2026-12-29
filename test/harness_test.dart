import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('the teardown waits for a temp dir that cannot be deleted yet (#77)', () async {
    final h = Harness.create()..file('held.txt', 'x');
    // A directory without write permission keeps its files, as an open file does on Windows.
    Process.runSync('chmod', ['500', h.workDir]);
    Timer(const Duration(milliseconds: 150), () => Process.runSync('chmod', ['700', h.workDir]));

    await deleteTemp(h.root);

    expect(h.root.existsSync(), isFalse);
    h.root.createSync(); // for the teardown of the harness
  }, skip: Platform.isWindows ? 'needs chmod' : null);
}
