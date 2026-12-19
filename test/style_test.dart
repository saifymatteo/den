import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  test('den.ui.style sends a style message; a later call replaces only its sections', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('look', '''
      den.on("session_start", function()
        den.ui.style({ prompt = { background = "#2a2f3a" }, bar = { color = "#8bd598" } })
      end)
      den.on("before_turn", function()
        den.ui.style({ code = { border = "rounded", color = "#626875", label = true }, bar = { background = "#000000" } })
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    // A client that connects after session_start still gets the style.
    expect(core.info['style'], {
      'prompt': {'background': '#2a2f3a'},
      'bar': {'color': '#8bd598'},
    });

    final seen = await prompt(core, 'hello');

    final merged = {
      'prompt': {'background': '#2a2f3a'},
      'bar': {'background': '#000000'},
      'code': {'border': 'rounded', 'color': '#626875', 'label': true},
    };
    expect(seen.where((m) => m['type'] == 'style'), [
      {'type': 'style', 'style': merged},
    ]);
    expect(core.info['style'], merged);
  });

  test('den.ui.style refuses unknown sections, fields, colors and borders', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('look', '''
      den.on("before_turn", function()
        for _, bad in ipairs({
          { side = {} },
          { prompt = { size = 2 } },
          { prompt = { color = "red" } },
          { code = { border = "wavy" } },
          { reply = { time = "yes" } },
        }) do
          local ok, err = pcall(den.ui.style, bad)
          den.ui.status("err" .. _, ok and "accepted" or err)
        end
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    final seen = await prompt(core, 'hello');

    expect(
      [for (final m in seen.where((m) => m['type'] == 'status')) m['text']],
      [
        contains('unknown section side'),
        contains('unknown field prompt.size'),
        contains('prompt.color must be a #rrggbb color'),
        contains('code.border must be one of'),
        contains('reply.time must be a boolean'),
      ],
    );
    expect(seen.where((m) => m['type'] == 'style'), isEmpty);
    expect(core.info['style'], isEmpty);
  });

  test('den-look loads by default and sets a style; disabled, it does not load', () async {
    final h = Harness.create();
    expect((await h.core(disabled: const {})).info['style'], isNotEmpty);
    expect((await h.core()).info['style'], isEmpty);
    expect((await h.core()).info['status'], isEmpty);
  });

  test('--disable turns off a bundled extension; den -p prints no bar items', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
        {'text': 'Hi.'},
      ]);
    expect(await h.cli(['--provider', 'echo', '-p', 'hi']), (0, 'Hi.\n', ''));
    expect(await h.cli(['--provider', 'echo', '--disable', 'den-look', '-p', 'hi']), (0, 'Hi.\n', ''));
    expect(await h.cli(['--provider', 'echo', '--disable', 'echo', '-p', 'hi']), (
      1,
      '',
      'den: unknown provider "echo"; known: claude-code\n',
    ));
  });
}
