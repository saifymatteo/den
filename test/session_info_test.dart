import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  test('the session message has the cwd and no branch outside git', () async {
    final h = Harness.create();
    final core = await h.core();

    expect(core.info['cwd'], Directory(h.workDir).absolute.path);
    expect(core.info, containsPair('branch', null));
  });

  test('the session message has the branch of the git repository around the cwd', () async {
    final h = Harness.create();
    Directory('${h.workDir}/.git').createSync();
    h.file('.git/HEAD', 'ref: refs/heads/feat/look\n');
    Directory('${h.workDir}/sub').createSync();
    final core = await h.core(cwd: '${h.workDir}/sub');

    expect(core.info['branch'], 'feat/look');
  });

  test('a git worktree and a detached HEAD give a branch', () async {
    final h = Harness.create();
    final gitDir = Directory('${h.root.path}/main.git/worktrees/wt')..createSync(recursive: true);
    File('${gitDir.path}/HEAD').writeAsStringSync('0123456789abcdef0123456789abcdef01234567\n');
    // A worktree has a .git file that points to its git dir.
    h.file('.git', 'gitdir: ${gitDir.path}\n');
    final core = await h.core();

    expect(core.info['branch'], '0123456');
  });
}
