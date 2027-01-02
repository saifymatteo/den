import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/link.dart';
import 'package:den/src/tui/long_column.dart';
import 'package:den/src/tui/markdown.dart';
import 'package:den/src/tui/source_text.dart';
import 'package:den/src/tui/theme.dart';
import 'package:nocterm/nocterm.dart'
    show
        BuildContext,
        ClipboardManager,
        FontWeight,
        Offset,
        RenderObject,
        SingleChildRenderObjectComponent,
        Size,
        TextStyle;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
// ignore: implementation_imports
import 'package:nocterm/src/framework/terminal_canvas.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

final palette = builtInThemes[defaultTheme]!;
final onExtension = palette.on(palette.extensionBackground);
final onTool = palette.on(palette.toolBackground);

/// What an extension puts into a prompt, as the core sends it.
Map<String, Object?> extra(String text) => {
  'type': 'prompt',
  'from': 'some',
  'text': text,
  'notes': ['a note'],
};

/// The messages of a call to [tool] with its result.
List<Map<String, Object?>> call(String path, String content, {String tool = 'read', bool isError = false}) => [
  {
    'type': 'tool_call',
    'id': path,
    'name': tool,
    'input': {'path': path},
  },
  {'type': 'tool_result', 'id': path, 'content': content, 'is_error': isError},
];

/// Shows [messages] with all blocks open, then runs [check]. `send` shows one more message.
Future<void> show(
  List<Map<String, Object?>> messages,
  FutureOr<void> Function(NoctermTester tester, Future<void> Function(Map<String, Object?>) send) check, {
  Size size = const Size(80, 50),
}) async {
  final core = await Harness.create().core();
  final stream = StreamController<Map<String, Object?>>.broadcast(sync: true);
  await testNocterm('blocks', size: size, (tester) async {
    await tester.pumpComponent(DenTui(messages: stream.stream, send: (_) {}, info: core.info));
    Future<void> send(Map<String, Object?> message) async {
      stream.add(message);
      await tester.pump();
    }

    for (final message in messages) {
      await send(message);
    }
    await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: ModifierKeys(ctrl: true)));
    await tester.pump();
    await check(tester, send);
  });
}

/// The style of the first sign of [text], which is on the screen once.
TextStyle styleOf(NoctermTester tester, String text) {
  final at = tester.terminalState.findText(text).single;
  return tester.terminalState.getCellAt(at.x, at.y)!.style;
}

/// The rows from the one with [first] to the one with [last], without the [indent] at the left.
List<String> rows(NoctermTester tester, String first, String last, {required int indent}) {
  final all = [
    for (final row in tester.terminalState.getText().split('\n'))
      row.trimRight().length > indent ? row.trimRight().substring(indent) : '',
  ];
  return all.sublist(all.indexWhere((r) => r.contains(first)), all.lastIndexWhere((r) => r.contains(last)) + 1);
}

void main() {
  group('a message of an extension', () {
    test('a skill renders as markdown between its tags', () async {
      const text =
          '<skill name="grill" location="/s/grill/SKILL.md">\nRelative paths start at /s/grill.\n\n'
          '# Grill\n\nAsk **one** question, see `plan.md` and [docs](https://example.com).\n\n- first\n- second\n\n'
          '```sh\ndart test\n```\n\n| A | B |\n|---|---|\n| cell | two |\n</skill>\n\nthe request';
      await show([extra(text)], (tester, _) async {
        TextStyle style(String text) => styleOf(tester, text);
        expect(style('<skill name="grill" location="/s/grill/SKILL.md">').color, onExtension.dim);
        expect(style('</skill>').color, onExtension.dim);
        expect(style('Relative paths').color, palette.bandText);
        expect(style('Grill').color, onExtension.accent);
        expect(style('Grill').fontWeight, FontWeight.bold);
        expect(style('Ask').color, palette.bandText);
        expect(style('one').fontWeight, FontWeight.bold);
        expect(style('plan.md').color, onExtension.code);
        expect(style('docs').color, LinkColor(onExtension.link, 'https://example.com'));
        expect(style('- first').color, onExtension.accent);
        expect(style('first').color, palette.bandText);
        expect(style('dart test').color, onExtension.good);
        expect(style('cell').color, palette.bandText);
        expect(style('the request').color, palette.bandText);
        expect(style('cell').backgroundColor, palette.extensionBackground);
        final screen = tester.terminalState.getText();
        expect(screen, isNot(contains('# Grill')));
        expect(screen, isNot(contains('**')));
        expect(screen, isNot(contains('|---|')));
        expect(screen, isNot(contains('copy code')), reason: 'the block has one button for all of it');

        final title = tester.terminalState.findText('a note').single;
        await tester.hover(title.x, title.y);
        final button = tester.terminalState.findText('copy text').single;
        await tester.tap(button.x, button.y);
        expect(ClipboardManager.paste(), text);
      });
    });

    test('text that is no markdown keeps each line, space and sign', () async {
      const text =
          'Background job 1 ended after 3 s: [exit code 1]\nCommand: rm **/a_*.txt `date` \\*\nExpected: 3 rows\n'
          '  Actual: 2 rows\n\n\n    at main (a.dart:1)';
      await show([extra(text)], (tester, _) {
        expect(rows(tester, 'Background job', 'at main', indent: 4), text.split('\n'));
        expect(styleOf(tester, 'Expected').color, palette.bandText);
      });
    });

    test('a report keeps the line breaks inside a paragraph', () async {
      await show([extra('worker 1 reported.\n\n## Done\nline one\nline two\n')], (tester, _) {
        expect(rows(tester, 'line one', 'line two', indent: 4), ['line one', 'line two']);
      });
    });

    group('leaves out its title at the start of the text', () {
      for (final (name, title, text, shown) in [
        (
          'with the punctuation',
          'job 1 ended',
          'job 1 ended. This is automatic.\nlast',
          ['This is automatic.', 'last'],
        ),
        ('with blank lines', 'job 1 ended', 'job 1 ended:\n\n  deep\nlast', ['  deep', 'last']),
        ('with a dash', 'job 1 ended', 'job 1 ended - at once\nlast', ['at once', 'last']),
        ('not a part of a word', 'job 1', 'job 10 ended\nlast', ['job 10 ended', 'last']),
        ('not a title with other letters', 'Job 1', 'job 1 ended\nlast', ['job 1 ended', 'last']),
        ('not in the middle', 'job 1', 'The job 1 ended\nlast', ['The job 1 ended', 'last']),
        ('not the signs of the text', 'job 1', 'job 1\n- **/a_*.txt\n\nlast', ['- **/a_*.txt', 'last']),
      ]) {
        test(name, () async {
          await show(
            [
              {'type': 'prompt', 'from': 'some', 'text': text, 'label': title},
            ],
            (tester, _) async {
              expect(tester.terminalState, containsText('▾ $title (ctrl+o to collapse)'));
              final all = rows(tester, '$title (', 'last', indent: 4);
              expect(all.skip(1).where((row) => row.isNotEmpty), shown);

              final at = tester.terminalState.findText('▾ $title').single;
              await tester.hover(at.x, at.y);
              final button = tester.terminalState.findText('copy text').single;
              await tester.tap(button.x, button.y);
              expect(ClipboardManager.paste(), text);
            },
          );
        });
      }

      test('and opens nothing when there is no more text', () async {
        await show(
          [
            {'type': 'prompt', 'from': 'some', 'text': 'job 1 ended.', 'label': 'job 1 ended'},
          ],
          (tester, _) {
            expect(tester.terminalState, containsText('┃ job 1 ended'));
            expect(tester.terminalState, isNot(containsText('job 1 ended (')));
            expect(tester.terminalState, isNot(containsText('job 1 ended.')));
          },
        );
      });
    });

    test('separateTags leaves a code block and tags inside a line alone', () {
      expect(separateTags('<a>\n# T\n</a>'), '\n<a>\n\n# T\n\n</a>\n');
      expect(separateTags('```html\n<a>\n```'), '```html\n<a>\n```');
      expect(separateTags('an <a> b\n<a>x</a>'), 'an <a> b\n<a>x</a>');
    });
  });

  group('the output of a tool', () {
    test('a markdown file has colors and keeps its text', () async {
      const text = '# Title\n\nSome **bold** and `code`.\n\n\n-   item\n  1. deep\n\n```dart\nfinal x = 1;\n```';
      await show(call('notes.md', text), (tester, _) {
        TextStyle style(String text) => styleOf(tester, text);
        expect(rows(tester, '# Title', '```', indent: 6), text.split('\n'));
        expect(style('# Title').color, onTool.accent);
        expect(style('# Title').fontWeight, FontWeight.bold);
        expect(style('Some').color, palette.bandText);
        expect(style('**bold**').fontWeight, FontWeight.bold);
        expect(style('`code`').color, onTool.code);
        expect(style('-   item').color, onTool.accent);
        expect(style('1. deep').color, onTool.accent);
        expect(style('final').color, onTool.accent);
        expect(style('Some').backgroundColor, palette.toolBackground);
      });
    });

    test('a code file has the colors of its language; the note of read has not', () async {
      const text = "// Why.\nfinal name = 'den';\n[lines 1-2 of 9; use offset 3 to continue]";
      await show(call('lib/a.dart', text), (tester, _) {
        expect(styleOf(tester, '// Why.').color, onTool.dim);
        expect(styleOf(tester, 'final').color, onTool.accent);
        expect(styleOf(tester, 'name').color, palette.bandText);
        expect(styleOf(tester, "'den'").color, onTool.good);
        expect(styleOf(tester, '[lines').color, palette.dim);
      });
    });

    test('the fields at the top of a markdown file are no heading', () async {
      await show(call('SKILL.md', '---\nname: grill\nurl: x\n---\n\n# Title\n\n---\n\nlast\n---'), (tester, _) {
        expect(styleOf(tester, 'url').color, onTool.info);
        expect(styleOf(tester, 'url').fontWeight, isNot(FontWeight.bold));
        expect(styleOf(tester, '# Title').color, onTool.accent);
        expect(styleOf(tester, 'last').fontWeight, FontWeight.bold);
      });
    });

    test('a long line wraps under its start', () async {
      await show(call('a.md', '${'word ' * 14}end'), (tester, _) {
        expect(tester.terminalState.findText('end').single.x, 6);
      });
    });

    test('added and removed lines of a patch have colors', () async {
      await show(call('a.patch', '@@ -1 +1 @@\n-old\n+new'), (tester, _) {
        expect(styleOf(tester, '-old').color, onTool.bad);
        expect(styleOf(tester, '+new').color, onTool.good);
      });
    });

    test('an error stays red; other tools and unknown files stay dim', () async {
      await show(
        [
          ...call('gone.md', '# no such file', isError: true),
          ...call('b.md', '# Applied', tool: 'edit'),
          ...call('data.unknown', '# data'),
        ],
        (tester, _) {
          expect(styleOf(tester, '# no such file').color, palette.bad);
          expect(styleOf(tester, '# Applied').color, palette.dim);
          expect(styleOf(tester, '# data').color, palette.dim);
        },
      );
    });

    test('blank lines at the end do not show, and the count of hidden lines leaves them out', () async {
      await show(
        [
          ...call('a.dart', 'final a = 1;\n\nfinal b = 2;\n'),
          ...call('blank.txt', '\n\n'),
          ...call('b.txt', 'one\ntwo\n \n\n', isError: true),
        ],
        (tester, _) async {
          int row(String text) => tester.terminalState.findText(text).single.y;
          final lines = tester.terminalState.getText().split('\n');
          expect(row('final b') - row('final a'), 2, reason: 'a blank line inside stays');
          expect(lines[row('final b') + 1], contains('───'), reason: 'the line before the next call');
          expect(lines[row('two') + 1].trimRight(), '┃', reason: 'the blank row of the band');
          expect(lines[row('two') + 2].trimRight(), isNot('┃'));
          await tester.tap(5, row('two'));
          expect(tester.terminalState, containsText('… 1 more lines'));
        },
      );
    });

    test('copies the raw text', () async {
      await show(call('a.md', '# T\n\n**b**\n'), (tester, _) async {
        final title = tester.terminalState.findText('read a.md').single;
        await tester.hover(title.x, title.y);
        final button = tester.terminalState.findText('copy output').single;
        await tester.tap(button.x, button.y);
        expect(ClipboardManager.paste(), '# T\n\n**b**\n');
      });
    });
  });

  test('new output does not parse or color the open blocks before it again', () async {
    await show([extra('# Skill'), ...call('a.dart', 'final a = 1;')], (tester, send) async {
      final (markdown, source) = (tester.findComponent<Markdown>(), tester.findComponent<SourceText>());
      expect(markdown, isNotNull);
      expect(source, isNotNull);
      await send({'type': 'thinking_delta', 'text': 'more'});
      expect(tester.findComponent<Markdown>(), same(markdown));
      expect(tester.findComponent<SourceText>(), same(source));
    });
  });

  test('a long file shows its end, and a very long line has one color', () async {
    final lines = [for (var i = 0; i < 5000; i++) 'final v$i = $i;'];
    await show(call('a.dart', lines.join('\n')), (tester, _) {
      expect(styleOf(tester, 'final v4999').color, onTool.accent);
    });
    await show(call('a.dart', 'final a = 1; ${'x' * 1000}'), (tester, _) {
      expect(styleOf(tester, 'final').color, palette.bandText);
    });
  });

  test('headings of all levels show without their signs, also in a list', () async {
    await testNocterm('headings', (tester) async {
      await tester.pumpComponent(const Markdown('# One\n\n## Two\n\n### Three\n\n###### Six\n\n- item\n\n  ### Inner'));
      expect(tester.terminalState, isNot(containsText('#')));
      final accent = builtInThemes[defaultTheme]!.accent;
      for (final (text, weight) in [
        ('One', FontWeight.bold),
        ('Two', FontWeight.bold),
        ('Three', null),
        ('Six', null),
        ('Inner', null),
      ]) {
        final style = styleOf(tester, text);
        expect((style.color, style.fontWeight), (accent, weight), reason: text);
      }
    });
  });

  test('a long column draws only the rows on the screen', () async {
    await testNocterm('long', size: const Size(20, 5), (tester) async {
      final drawn = <int>[];
      await tester.pumpComponent(LongColumn(children: [for (var i = 0; i < 50; i++) _Row(() => drawn.add(i))]));
      expect(drawn, [0, 1, 2, 3, 4]);
    });
  });
}

/// A row that tells when it is drawn.
class _Row extends SingleChildRenderObjectComponent {
  const _Row(this.onPaint);
  final void Function() onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRow(onPaint);
}

class _RenderRow extends RenderObject {
  _RenderRow(this.onPaint);
  final void Function() onPaint;

  @override
  void performLayout() => size = constraints.constrain(const Size(1, 1));

  @override
  void paint(TerminalCanvas canvas, Offset offset) {
    super.paint(canvas, offset);
    onPaint();
  }
}
