import 'dart:io';

import 'package:den/src/core/confine.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('.. after a symlink goes where the system goes, not to the directory that holds the link', () {
    final h = Harness.create();
    final child = Directory('${h.root.path}/other/child')..createSync(recursive: true);
    Link('${h.workDir}/link').createSync(child.path);

    expect(absolutePath('${h.workDir}/link/..'), child.parent.resolveSymbolicLinksSync());
    expect(absolutePath('${h.workDir}/none/..'), h.workDir);
    expect(absolutePath('${child.path}/..'), child.parent.path);
  }, skip: Platform.isWindows ? 'needs the right to create symlinks' : null);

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
