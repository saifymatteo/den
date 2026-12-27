import 'dart:io';

import 'package:den/src/core/dotenv.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  void write(Harness h, String text) => File('${h.dataDir}/.env').writeAsStringSync(text);

  test('no .env file gives no variables', () {
    expect(readDotEnv(Harness.create().dataDir, const {}), isEmpty);
  });

  test('the format is the one of pi: comments, quotes and references', () {
    final h = Harness.create();
    write(h, r"""
# a comment
PLAIN = a=b
QUOTED="two words"
SINGLE='$HOME_DIR/x'
BRACED=${PLAIN}!
MISSING=$NOPE
LOOP_A=$LOOP_B
LOOP_B=$LOOP_A
SET=from file
not a variable
""");

    expect(readDotEnv(h.dataDir, const {'HOME_DIR': '/home/me', 'SET': 'from shell'}), {
      'PLAIN': 'a=b',
      'QUOTED': 'two words',
      'SINGLE': '/home/me/x',
      'BRACED': 'a=b!',
      'MISSING': r'$NOPE',
      'LOOP_A': r'$LOOP_A',
      'LOOP_B': r'$LOOP_B',
    });
  });

  test('a .env variable reaches den.env and child processes; the environment of den wins', () async {
    final h = Harness.create();
    write(h, 'DEN_TEST_TOKEN=abc\nDEN_TEST_SET=from file\nPATH=nowhere\n');
    h.vars['DEN_TEST_SET'] = 'from shell';
    final ext = h.extension(
      'env',
      """
      local loaded = den.env("DEN_TEST_TOKEN")
      den.command("show", function()
        local windows = den.platform() == "windows"
        local proc = den.proc.spawn({
          cmd = windows and "cmd.exe" or "sh",
          args = windows and { "/c", "echo %DEN_TEST_TOKEN%" } or { "-c", "echo \$DEN_TEST_TOKEN" },
        })
        local out = proc:collect()
        return table.concat({ loaded, den.env("DEN_TEST_SET"), (out:gsub("%s+\$", "")) }, "|")
      end)
    """,
      capabilities: ['env', 'proc'],
    );
    final core = await h.core(extensions: [ext]);
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');

    core.send({'type': 'command', 'name': 'show', 'args': ''});

    expect((await done)['text'], 'abc|from shell|abc');
  });

  test('a child process never gets the resume token of the terminal (OSC 7577)', () async {
    final h = Harness.create();
    write(h, 'OSC7577_TOKEN=hidden\nDEN_TEST_SET=shown\n');
    final ext = h.extension(
      'env',
      """
      den.command("show", function()
        local windows = den.platform() == "windows"
        local proc = den.proc.spawn({ cmd = windows and "cmd.exe" or "sh", args = { windows and "/c" or "-c", windows and "set" or "env" } })
        return (proc:collect())
      end)
    """,
      capabilities: ['proc'],
    );
    final core = await h.core(extensions: [ext]);
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');

    core.send({'type': 'command', 'name': 'show', 'args': ''});

    final text = (await done)['text'];
    expect(text, contains('DEN_TEST_SET=shown'));
    expect(text, isNot(contains('OSC7577_TOKEN')));
  });
}
