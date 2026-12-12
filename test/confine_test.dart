import 'package:den/src/core/confine.dart';
import 'package:test/test.dart';

void main() {
  test('the Windows separator regex is valid and strips / and \\', () {
    final re = leadingSeparators(windows: true);

    expect(r'\\dir\file'.replaceFirst(re, ''), r'dir\file');
    expect('/dir'.replaceFirst(re, ''), 'dir');
  });

  test('the POSIX separator regex strips only /', () {
    final re = leadingSeparators(windows: false);

    expect('//dir'.replaceFirst(re, ''), 'dir');
    expect(r'\dir'.replaceFirst(re, ''), r'\dir');
  });
}
