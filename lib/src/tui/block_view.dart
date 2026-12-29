import 'package:nocterm/nocterm.dart';

import 'copy_cell.dart';
import 'format.dart';
import 'look.dart';
import 'markdown.dart';
import 'transcript.dart';

/// Lines of the output of a running tool shown before they are cut.
const shortResultLines = 4;

/// Draws one [Block] of the transcript in the [look].
class BlockView extends StatelessComponent {
  const BlockView({
    super.key,
    required this.block,
    required this.look,
    required this.expandKey,
    required this.onCopy,
    required this.update,
  });

  final Block block;
  final Look look;

  /// The key that opens all blocks, for the hints.
  final String expandKey;
  final void Function(String text) onCopy;

  /// Runs a change of a block and draws the screen again.
  final void Function(void Function() change) update;

  static const _grey = TextStyle(color: Colors.grey);

  /// Whether [block] draws a box from the left edge of the screen, as in pi;
  /// the box pads its text itself.
  static bool hasOwnEdge(Block block, Look look) => switch (block) {
    Prompt() => look.color('prompt', 'background') != null,
    ToolGroup() => look['tool']?['border'] != null,
    _ => false,
  };

  @override
  Component build(BuildContext context) => switch (block) {
    Note(:final text, :final color) => Text(text, style: TextStyle(color: color)),
    Hint(:final text) => Text('· ${text.replaceAll('\n', '\n  ')}', style: _grey),
    final Extra extra => _extra(extra),
    Prompt(:final text) => _prompt(text),
    Stamp(:final at, :final took) => Text(
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')} · '
      '${(took.inMilliseconds / 1000).toStringAsFixed(1)}s',
      style: TextStyle(color: look.color('reply', 'color') ?? Colors.grey),
    ),
    final Reply reply => reply.view(look, _reply),
    final ToolGroup group => _group(group),
    final Thinking thinking => _thinking(thinking),
    final Compaction compaction => _compaction(compaction),
  };

  void _flip(Foldable foldable) => update(() => foldable.open = !foldable.open);

  /// A sent prompt: `> text`, or with a `prompt` background a tinted box
  /// with one row and one column of padding and no `>`, as in pi.
  Component _prompt(String text) {
    final background = look.color('prompt', 'background');
    final style = TextStyle(color: look.color('prompt', 'color') ?? Colors.cyan, backgroundColor: background);
    if (background == null) return Text('> $text', style: style);
    // The row makes the box as wide as the screen.
    return Row(
      children: [
        Expanded(
          child: Container(
            color: background,
            padding: const EdgeInsets.all(1),
            child: Text(text, style: style),
          ),
        ),
      ],
    );
  }

  /// A block of a reply, with buttons that copy it while the mouse is on it.
  Component _cell(Component block, List<CopyAction> actions) =>
      CopyCell(actions: actions, onCopy: onCopy, child: block);

  /// Markdown ([Markdown]), or with a `code` style, markdown parts between framed code
  /// blocks. A frame has the border and color of the style, and the language
  /// as its title when `label` is true. A fence still open while the reply
  /// streams frames the rest.
  Component _reply(String text) {
    final code = look['code'];
    if (code == null) return Markdown(text.trimRight(), cell: _cell);
    final color = look.color('code', 'color') ?? Colors.grey;
    final border = BoxBorder.all(color: color, style: BoxBorderStyle.values.byName('${code['border'] ?? 'solid'}'));
    final parts = [
      for (final part in _splitFences(text))
        if (part.lang == null)
          if (part.body.trim().isNotEmpty) Markdown(part.body.trimRight(), cell: _cell) else ...[]
        else
          _cell(
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                border: border,
                title: code['label'] == true && part.lang!.isNotEmpty
                    ? BorderTitle(
                        text: part.lang!,
                        style: TextStyle(color: color),
                      )
                    : null,
              ),
              child: Text(part.body.trimRight(), style: TextStyle(color: const MarkdownColors().codeBlock)),
            ),
            [(label: 'copy', text: part.body.trimRight())],
          ),
    ];
    // One blank line between parts, as between markdown blocks.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, part) in parts.indexed) ...[if (i > 0) const Text(''), part],
      ],
    );
  }

  /// `Thinking...` in dim italic, as pi shows hidden thinking; open, the
  /// whole text in the same style. A click opens or closes it.
  Component _thinking(Thinking thinking) => GestureDetector(
    onTap: () => _flip(thinking),
    child: Text(
      thinking.open ? '${thinking.text}'.trimRight() : 'Thinking...',
      style: const TextStyle(color: Colors.grey, fontStyle: FontStyle.italic),
    ),
  );

  /// `▸ skill grilling`; open, the text that the model got too. A click opens or closes it.
  Component _extra(Extra extra) {
    return GestureDetector(
      onTap: () => _flip(extra),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${extra.open ? '▾' : '▸'} ${extra.title}',
                  // customMessageLabel of pi's dark theme.
                  style: const TextStyle(color: Color(0x9575cd), fontWeight: FontWeight.bold),
                ),
                TextSpan(text: ' ($expandKey to ${extra.open ? 'collapse' : 'show'})', style: _grey),
              ],
            ),
          ),
          if (extra.open)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 1),
              child: Text(extra.text, style: _grey),
            ),
        ],
      ),
    );
  }

  /// `▸ Compacted the context: 249k → about 107k tokens`, then what the summary
  /// replaced; open, the summary too. A click opens or closes it.
  Component _compaction(Compaction compaction) {
    final data = compaction.data;
    String count(Object? n, String noun) => '$n $noun${n == 1 ? '' : 's'}';
    final size = switch ((data['before'], data['after'])) {
      (final int before, final int after) => ': ${formatTokens(before)} → about ${formatTokens(after)} tokens',
      _ => '',
    };
    return GestureDetector(
      onTap: () => _flip(compaction),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(text: '${compaction.open ? '▾' : '▸'} Compacted the context$size'),
                TextSpan(text: ' ($expandKey to ${compaction.open ? 'collapse' : 'show the summary'})', style: _grey),
              ],
            ),
          ),
          if (data['prompts'] != null)
            Text(
              '  A summary replaces ${count(data['prompts'], 'prompt')} and ${count(data['tool_calls'], 'tool call')}. '
              'The last prompt and all after it stay in full.',
              style: _grey,
            ),
          if (compaction.open) Padding(padding: const EdgeInsets.all(1), child: Markdown('${data['summary']}'.trim())),
        ],
      ),
    );
  }

  /// A group: its summary line, then the call lines that show. With a `tool`
  /// style the group sits in a frame with the border and color of the style.
  /// A click anywhere on a row counts, also right of its text. The click areas
  /// lie side by side: of two nested ones, Nocterm would run both.
  Component _group(ToolGroup group) {
    final accent = look.color('tool', 'color') ?? Colors.magenta;
    // A closed group still shows the calls that run or failed.
    final shown = group.open ? group.tools : group.tools.where((t) => t.result == null || t.isError);
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          onTap: () => _flip(group),
          child: RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${group.open ? '▾' : '▸'} ${groupSummary([for (final t in group.tools) t.name])}',
                  style: TextStyle(color: accent, fontWeight: FontWeight.bold),
                ),
                TextSpan(text: ' ($expandKey to ${group.open ? 'collapse' : 'expand'})', style: _grey),
              ],
            ),
          ),
        ),
        for (final tool in shown) _tool(tool),
      ],
    );
    final border = look['tool']?['border'];
    if (border == null) return column;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      decoration: BoxDecoration(
        border: BoxBorder.all(color: accent, style: BoxBorderStyle.values.byName('$border')),
      ),
      child: column,
    );
  }

  /// A call line, `▸ ✓ read a.txt`; under it the output: all of it when the
  /// call is open, the first lines while it runs, the first error line when
  /// it failed. A click on any of it opens or closes the call.
  Component _tool(ToolCall tool) {
    final result = tool.result;
    final body = result ?? '${tool.output}'.trimRight();
    final lines = body.isEmpty ? const <String>[] : body.split('\n');
    final limit = tool.open ? lines.length : (result == null ? shortResultLines : (tool.isError ? 1 : 0));
    final cut = lines.length > limit;
    final shown = cut ? lines.take(limit) : lines;
    final (mark, markColor) = switch ((result, tool.isError)) {
      (null, _) => ('…', Colors.grey),
      (_, true) => ('✗', Colors.red),
      _ => ('✓', Colors.green),
    };
    final output = tool.isError ? Colors.red : Colors.grey;
    return GestureDetector(
      onTap: () => _flip(tool),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(text: '  ${tool.open ? '▾' : '▸'} '),
                TextSpan(
                  text: '$mark ',
                  style: TextStyle(color: markColor),
                ),
                TextSpan(
                  text: tool.name,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' ${callArgument(tool.name, tool.input)}',
                  style: TextStyle(color: Colors.magenta),
                ),
              ],
            ),
            maxLines: tool.open ? null : 1,
          ),
          if (result == null) const Text('    running…', style: _grey),
          for (final line in shown) Text('    $line', style: TextStyle(color: output)),
          if (cut && limit > 0) Text('    … ${lines.length - limit} more lines (click to open)', style: _grey),
        ],
      ),
    );
  }
}

/// Splits markdown [text] at its ``` fences: parts with a null `lang` are
/// markdown; the others are the bodies of code blocks with their language
/// (empty when the fence names none).
List<({String? lang, String body})> _splitFences(String text) {
  final parts = <({String? lang, String body})>[];
  final body = StringBuffer();
  String? lang;
  for (final line in text.split('\n')) {
    final fence = RegExp(r'^\s*```\s*(\S*)').firstMatch(line);
    if (fence == null) {
      body.writeln(line);
      continue;
    }
    parts.add((lang: lang, body: '$body'));
    body.clear();
    lang = lang == null ? fence[1]! : null;
  }
  parts.add((lang: lang, body: '$body'));
  return parts;
}
