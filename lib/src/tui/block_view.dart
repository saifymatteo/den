import 'package:nocterm/nocterm.dart';

import 'band.dart';
import 'copy_button.dart';
import 'format.dart';
import 'look.dart';
import 'markdown.dart';
import 'theme.dart';
import 'transcript.dart';

/// Draws one [Block] of the transcript in the [look].
class BlockView extends StatelessComponent {
  const BlockView({
    super.key,
    required this.block,
    required this.look,
    required this.palette,
    required this.expandKey,
    required this.onCopy,
    required this.update,
  });

  final Block block;
  final Look look;
  final Palette palette;

  /// The key that opens all blocks, for the hints.
  final String expandKey;
  final void Function(String text) onCopy;

  /// Runs a change of a block and draws the screen again.
  final void Function(void Function() change) update;

  TextStyle get _grey => TextStyle(color: palette.dim);

  /// Whether [block] is a [Band], which starts at the left edge of the screen.
  static bool isBand(Block block) => block is Prompt || block is Extra || block is ToolGroup;

  @override
  Component build(BuildContext context) => switch (block) {
    Note(:final text, :final color) => Text(text, style: TextStyle(color: palette.colorOf(color))),
    Hint(:final text) => Text('· ${text.replaceAll('\n', '\n  ')}', style: _grey),
    final Extra extra => _extra(extra),
    Prompt(:final text) => _prompt(text),
    final Stamp stamp => _stamp(stamp),
    final Reply reply => reply.view(look, _reply),
    final ToolGroup group => _group(group),
    final Thinking thinking => _thinking(thinking),
    final Compaction compaction => _compaction(compaction),
  };

  void _flip(Foldable foldable) => update(() => foldable.open = !foldable.open);

  /// The sign of a block that hides something while it is closed.
  static String _sign(Foldable foldable) => foldable.open ? '▾ ' : '▸ ';

  /// A sent prompt.
  Component _prompt(String text) => Band(
    bar: palette.accent,
    background: palette.colorOf(look.color('prompt', 'background')) ?? palette.promptBackground,
    child: Text(
      text,
      style: TextStyle(
        color: palette.colorOf(look.color('prompt', 'color')) ?? palette.bandText,
        fontWeight: FontWeight.bold,
      ),
    ),
  );

  Component _reply(String text) => Markdown(text.trimRight(), codeColor: look.color('code', 'color'), onCopy: onCopy);

  /// The end of a turn: `14:32 · 3.1s`, and a button that copies the last reply as markdown.
  Component _stamp(Stamp stamp) {
    String two(int n) => n.toString().padLeft(2, '0');
    return Row(
      children: [
        Text(
          '${two(stamp.at.hour)}:${two(stamp.at.minute)} · ${(stamp.took.inMilliseconds / 1000).toStringAsFixed(1)}s',
          style: TextStyle(color: palette.colorOf(look.color('reply', 'color')) ?? palette.dim),
        ),
        if (stamp.reply case final reply?) ...[
          const SizedBox(width: 2),
          CopyButton(action: (label: 'copy reply', text: reply), onCopy: onCopy),
        ],
      ],
    );
  }

  /// `Thinking...` in dim italic; open, the whole text in the same style. A click opens or closes it.
  Component _thinking(Thinking thinking) => GestureDetector(
    onTap: () => _flip(thinking),
    child: Text(
      thinking.open ? '${thinking.text}'.trimRight() : 'Thinking...',
      style: TextStyle(color: palette.dim, fontStyle: FontStyle.italic),
    ),
  );

  /// A message of an extension to the model: `▸ skill grilling` in colors of its own, so it is never taken for a
  /// prompt of the user. Open, it shows the text too. A click opens or closes it.
  Component _extra(Extra extra) => GestureDetector(
    onTap: extra.text.isEmpty ? null : () => _flip(extra),
    child: Band(
      bar: palette.extension,
      background: palette.extensionBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${extra.text.isEmpty ? '' : _sign(extra)}${extra.title}',
                  style: TextStyle(color: palette.extension, fontWeight: FontWeight.bold),
                ),
                if (extra.text.isNotEmpty)
                  TextSpan(text: ' ($expandKey to ${extra.open ? 'collapse' : 'show'})', style: _grey),
              ],
            ),
          ),
          if (extra.open && extra.text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 1),
              child: Text(extra.text, style: TextStyle(color: palette.bandText)),
            ),
        ],
      ),
    ),
  );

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
                TextSpan(text: '${_sign(compaction)}Compacted the context$size'),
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

  /// A group: `▸ ✓ Read 2 files  lib/a.dart`, with the last call while it is closed, then the call lines that
  /// show. The bar and the sign tell whether a call runs or failed. `▸` is there only when a closed group hides a
  /// call.
  /// A click anywhere on a row counts, also right of its text. The click areas lie side by side: of two
  /// nested ones, Nocterm would run both.
  Component _group(ToolGroup group) {
    final (sign, state) = group.tools.any((t) => t.result == null)
        ? ('…', palette.accent)
        : group.tools.any((t) => t.isError)
        ? ('✗', palette.bad)
        : ('✓', palette.good);
    final last = group.tools.last;
    final shown = group.open ? group.tools : group.urgent;
    final rows = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          onTap: group.folds ? () => _flip(group) : null,
          child: RichText(
            maxLines: 1,
            text: TextSpan(
              children: [
                if (group.folds) TextSpan(text: _sign(group), style: _grey),
                TextSpan(
                  text: '$sign ',
                  style: TextStyle(color: state),
                ),
                TextSpan(
                  text: groupSummary([for (final t in group.tools) t.name]),
                  style: TextStyle(
                    color: palette.colorOf(look.color('tool', 'color')) ?? palette.bandText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                // A call that shows its own line needs no second one here.
                if (shown.isEmpty) TextSpan(text: '  ${callArgument(last.name, last.input)}', style: _grey),
              ],
            ),
          ),
        ),
        for (final tool in shown) _tool(tool),
      ],
    );
    return Band(
      bar: state,
      background: palette.colorOf(look.color('tool', 'background')) ?? palette.toolBackground,
      child: rows,
    );
  }

  /// A call line, `▸ ✓ read a.txt`; under it the output: all of it when the
  /// call is open, else its [ToolCall.closedLines]. A click on any of it opens or closes the call, and `▸` shows,
  /// only when there is more to see.
  Component _tool(ToolCall tool) {
    final result = tool.result;
    final (lines, folds) = (tool.lines, tool.folds);
    final limit = tool.open ? lines.length : tool.closedLines;
    final cut = lines.length > limit;
    final (mark, markColor) = switch ((result, tool.isError)) {
      (null, _) => ('…', palette.dim),
      (_, true) => ('✗', palette.bad),
      _ => ('✓', palette.good),
    };
    final output = tool.isError ? palette.bad : palette.dim;
    return GestureDetector(
      onTap: folds ? () => _flip(tool) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(text: '  ${folds ? _sign(tool) : '  '}', style: _grey),
                TextSpan(
                  text: '$mark ',
                  style: TextStyle(color: markColor),
                ),
                TextSpan(
                  text: tool.name,
                  style: TextStyle(color: palette.bandText, fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' ${callArgument(tool.name, tool.input)}',
                  style: TextStyle(color: palette.code),
                ),
              ],
            ),
            // A finished call that cannot open shows its whole line at once.
            maxLines: tool.open || result != null && !folds ? null : 1,
          ),
          if (result == null) Text('    running…', style: _grey),
          for (final line in lines.take(limit)) Text('    $line', style: TextStyle(color: output)),
          if (cut && limit > 0) Text('    … ${lines.length - limit} more lines (click to open)', style: _grey),
        ],
      ),
    );
  }
}
