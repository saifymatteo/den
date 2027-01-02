import 'dart:convert';
import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';

import 'band.dart';
import 'copy_button.dart';
import 'copy_cell.dart';
import 'format.dart';
import 'image_view.dart';
import 'long_column.dart';
import 'line.dart';
import 'look.dart';
import 'markdown.dart';
import 'source_text.dart';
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
  static bool isBand(Block block) => switch (block) {
    Prompt() || Extra() || ToolGroup() || Compacting() || Compaction() => true,
    _ => false,
  };

  @override
  Component build(BuildContext context) => switch (block) {
    Note(:final text, :final color) => Text(text, style: TextStyle(color: palette.colorOf(color))),
    final Hint hint => _hint(hint),
    final Loaded loaded => _loaded(loaded),
    final Changelog changelog => _changelog(changelog),
    final Extra extra => _cell(() => [(label: 'copy text', text: extra.text)], _extra(extra)),
    Prompt(:final text) => _cell(() => [(label: 'copy prompt', text: text)], _prompt(text)),
    final Stamp stamp => _stamp(stamp),
    final Reply reply => reply.view.of((reply.text.length, look), () => _reply('${reply.text}')),
    // In an open group each call has its own buttons, so two never show at once.
    final ToolGroup group when group.open && group.tools.length > 1 => _group(group),
    final ToolGroup group => _cell(() => _callActions(group.tools), _group(group)),
    final Thinking thinking => _thinking(thinking),
    Compacting() => _compacting(),
    final Compaction compaction => _compaction(compaction),
    ShownImage(:final path, :final text, :final size) => ImageView(path, text: text, size: size),
  };

  void _flip(Foldable foldable) => update(() => foldable.open = !foldable.open);

  /// The sign of a block that hides something while it is closed.
  static String _sign(Foldable foldable) => foldable.open ? '▾ ' : '▸ ';

  Component _cell(List<CopyAction> Function() actions, Component child) =>
      CopyCell(actions: actions, onCopy: onCopy, child: child);

  /// What a cell of [tools] copies: the output and the input, each call under its name when there is more than one.
  static List<CopyAction> _callActions(List<ToolCall> tools) {
    String join(String Function(ToolCall tool) part) =>
        tools.length == 1 ? part(tools.single) : tools.map((t) => '# ${t.name}\n${part(t)}').join('\n\n');
    final verb = tools.length == 1 ? 'copy' : 'all';
    return [
      if (tools.any((t) => t.lines.isNotEmpty)) (label: '$verb output', text: join((t) => t.lines.join('\n'))),
      (label: '$verb input', text: join((t) => const JsonEncoder.withIndent('  ').convert(t.input))),
    ];
  }

  /// The result of a command. The name of the command stands over one with several lines.
  Component _hint(Hint hint) {
    final text = Text(hint.text, style: _grey);
    if (!hint.text.contains('\n')) return text;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [_title('/${hint.command}'), text]);
  }

  /// The title of a block that is no part of the conversation.
  Component _title(String title) => Text(
    title,
    style: TextStyle(color: palette.accent, fontWeight: FontWeight.bold),
  );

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

  /// `▸ den v0.4.0`, then a line for each kind: `skills  16: tdd, …`. Open, it shows all names, under the place that
  /// they come from. A click opens or closes it.
  Component _loaded(Loaded loaded) {
    // An extension chooses the kind, and a long one must leave room for the names.
    const maxKind = 16;
    final widest = loaded.kinds.fold(0, (width, item) => max(width, textWidth(item.kind)));
    final kindWidth = min(widest, maxKind) + 4;
    return GestureDetector(
      onTap: () => _flip(loaded),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${_sign(loaded)}${['den', ?loaded.version].join(' ')}',
                  style: TextStyle(color: palette.accent, fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' ($expandKey to ${loaded.open ? 'collapse' : 'show all'}) · / for commands',
                  style: _grey,
                ),
              ],
            ),
          ),
          for (final (:kind, :places) in loaded.kinds)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: kindWidth.toDouble(), child: Text('  ${cutText(kind, maxKind)}')),
                Expanded(child: loaded.open ? _places(places) : _names(places)),
              ],
            ),
        ],
      ),
    );
  }

  /// How many names there are, and the first ones, in one line.
  Component _names(Map<String?, List<String>> places) {
    final names = places.values.expand((names) => names);
    return Text('${names.length}: ${names.join(', ')}', style: _grey, maxLines: 1, overflow: TextOverflow.ellipsis);
  }

  Component _places(Map<String?, List<String>> places) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final MapEntry(key: place, value: names) in places.entries) ...[
        if (place != null) Text(place),
        Padding(
          padding: EdgeInsets.only(left: place == null ? 0 : 2),
          child: Text(names.join(', '), style: _grey),
        ),
      ],
    ],
  );

  Component _changelog(Changelog changelog) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [_title(changelog.title), const Text(''), Markdown(changelog.text)],
  );

  /// The end of a turn: `14:32 · 3.1s`.
  Component _stamp(Stamp stamp) {
    String two(int n) => n.toString().padLeft(2, '0');
    return Text(
      '${two(stamp.at.hour)}:${two(stamp.at.minute)} · ${(stamp.took.inMilliseconds / 1000).toStringAsFixed(1)}s',
      style: TextStyle(color: palette.colorOf(look.color('reply', 'color')) ?? palette.dim),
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
  /// prompt of the user. Open, it shows the [Extra.body] too, as [_extraText]. A click opens or closes it.
  Component _extra(Extra extra) => GestureDetector(
    onTap: extra.body.isEmpty ? null : () => _flip(extra),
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
                  text: '${extra.body.isEmpty ? '' : _sign(extra)}${extra.title}',
                  style: TextStyle(color: palette.extension, fontWeight: FontWeight.bold),
                ),
                if (extra.body.isNotEmpty)
                  TextSpan(text: ' ($expandKey to ${extra.open ? 'collapse' : 'show'})', style: _grey),
              ],
            ),
          ),
          if (extra.open && extra.body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 1),
              child: extra.view.of(palette, () => _extraText(extra.body)),
            ),
        ],
      ),
    ),
  );

  /// Markdown such as a skill or a report is rendered. Other text, such as the end of a job, keeps each sign and
  /// line.
  Component _extraText(String text) => PaletteScope(
    palette: palette.on(palette.extensionBackground),
    child: hasMarkdownBlocks(text)
        ? Markdown(separateTags(text), color: palette.bandText)
        : SourceText(text, language: markdownFile),
  );

  /// `  … Compacting the context`, with the signs in the columns of [_compaction].
  Component _compacting() => Band(
    bar: palette.accent,
    background: _toolBackground,
    child: _compactionTitle('  ', '…', palette.accent, 'Compacting the context'),
  );

  /// `▸ ✓ Compacted the context: 249k → about 107k tokens`, then what the summary replaced; open, the summary too. A
  /// click opens or closes it.
  Component _compaction(Compaction compaction) {
    final data = compaction.data;
    String count(Object? n, String noun) => '$n $noun${n == 1 ? '' : 's'}';
    final size = switch ((data['before'], data['after'])) {
      (final int before, final int after) => ': ${formatTokens(before)} → about ${formatTokens(after)} tokens',
      _ => '',
    };
    final hint = ' ($expandKey to ${compaction.open ? 'collapse' : 'show the summary'})';
    return GestureDetector(
      onTap: () => _flip(compaction),
      child: Band(
        bar: palette.good,
        background: _toolBackground,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _compactionTitle(_sign(compaction), '✓', palette.good, 'Compacted the context$size', hint: hint),
            if (data['prompts'] != null)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Text(
                  'A summary replaces ${count(data['prompts'], 'prompt')} and '
                  '${count(data['tool_calls'], 'tool call')}. The last prompt and all after it stay in full.',
                  style: _grey,
                ),
              ),
            if (compaction.open)
              Padding(
                padding: const EdgeInsets.only(left: 4, top: 1),
                child: PaletteScope(
                  palette: palette.on(_toolBackground),
                  child: Markdown('${data['summary']}'.trim(), color: palette.bandText),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Component _compactionTitle(String fold, String state, Color color, String title, {String hint = ''}) => RichText(
    text: TextSpan(
      children: [
        TextSpan(text: fold, style: _grey),
        TextSpan(
          text: '$state ',
          style: TextStyle(color: color),
        ),
        TextSpan(
          text: title,
          style: TextStyle(color: palette.bandText, fontWeight: FontWeight.bold),
        ),
        TextSpan(text: hint, style: _grey),
      ],
    ),
  );

  /// A group: `▸ ✓ Read 2 files  lib/a.dart`, with the last call while it is closed, then the call lines that
  /// show. The bar and the sign tell whether a call runs or failed. `▸` is there only when a closed group hides a
  /// call. The group of a skill, `▸ ✓ skill tdd`, has the colors of a message of an extension, as `/skill:tdd` does.
  /// A click anywhere on a row counts, also right of its text. The click areas lie side by side: of two
  /// nested ones, Nocterm would run both.
  Component _group(ToolGroup group) {
    final (sign, state) = group.tools.any((t) => t.result == null)
        ? ('…', palette.accent)
        : group.tools.any((t) => t.isError)
        ? ('✗', palette.bad)
        : ('✓', palette.good);
    final last = group.tools.last;
    final skill = group.skill;
    final shown = group.open ? group.tools : group.urgent;
    final signs = shown.any((t) => t.folds);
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
                  text: skill != null ? 'skill $skill' : groupSummary([for (final t in group.tools) t.name]),
                  style: TextStyle(
                    color: skill != null
                        ? palette.extension
                        : palette.colorOf(look.color('tool', 'color')) ?? palette.bandText,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                // A call that shows its own line needs no second one here.
                if (shown.isEmpty && skill == null)
                  TextSpan(text: '  ${callArgument(last.name, last.input)}', style: _grey),
              ],
            ),
          ),
        ),
        for (final tool in shown)
          group.open && group.tools.length > 1
              ? _cell(() => _callActions([tool]), _tool(tool, signs))
              : _tool(tool, signs),
      ],
    );
    return Band(
      bar: skill != null && state == palette.good ? palette.extension : state,
      background: skill != null ? palette.extensionBackground : _toolBackground,
      child: rows,
    );
  }

  Color get _toolBackground => palette.colorOf(look.color('tool', 'background')) ?? palette.toolBackground;

  /// What `read` adds under a part of a file.
  static final _readNote = RegExp(r'\n(\[lines \d+-\d+ of \d+; use offset \d+ to continue\])$');

  /// The [lines] of the output that show. The file that `read` shows has the colors of its language; other output
  /// is dim, and that of an error red.
  Component _output(ToolCall tool, List<String> lines) {
    final path = tool.name == 'read' && tool.result != null && !tool.isError ? tool.input : null;
    final language = path is Map && path['path'] is String ? languageOf(path['path'] as String) : null;
    if (language == null) {
      final style = TextStyle(color: tool.isError ? palette.bad : palette.dim);
      return LongColumn(children: [for (final line in lines) Text(line, style: style)]);
    }
    final text = lines.join('\n');
    final note = _readNote.firstMatch(text);
    return PaletteScope(
      palette: palette.on(_toolBackground),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SourceText(text.substring(0, note?.start), language: language),
          if (note != null) Text(note[1]!, style: _grey),
        ],
      ),
    );
  }

  /// A call line, `▸ ✓ read a.txt`; under it the output: all of it when the
  /// call is open, else its [ToolCall.closedLines]. A click on any of it opens or closes the call, and `▸` shows,
  /// only when there is more to see. A call that runs opens too, because its line can be cut.
  /// With [signs] a call without one keeps its room, in line with the others.
  ///
  /// The calls that the tool made itself ([isInner]) stand between the line and the output, one step to the right. They
  /// have click areas of their own, beside those of the call.
  Component _tool(ToolCall tool, bool signs, {bool isInner = false}) {
    final result = tool.result;
    final (lines, folds) = (tool.lines, tool.folds);
    final limit = tool.open ? lines.length : tool.closedLines;
    final cut = lines.length > limit;
    final (mark, markColor) = switch ((result, tool.isError)) {
      (null, _) => ('…', palette.dim),
      (_, true) => ('✗', palette.bad),
      _ => ('✓', palette.good),
    };
    final inner = (tool.open ? tool.inner : tool.closedInner).toList();
    final innerSigns = inner.any((t) => t.folds);
    Component area(List<Component> children) => GestureDetector(
      onTap: folds || result == null ? () => _flip(tool) : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        area([
          RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text:
                      '  ${folds
                          ? _sign(tool)
                          : signs
                          ? '  '
                          : ''}',
                  style: _grey,
                ),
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
          // For an inner call the sign is enough: many can run at the same time.
          if (result == null && !isInner && inner.isEmpty) Text('    running…', style: _grey),
        ]),
        for (final call in inner)
          Padding(padding: const EdgeInsets.only(left: 2), child: _tool(call, innerSigns, isInner: true)),
        area([
          if (limit > 0 && lines.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: tool.view.of((
                tool.result ?? tool.output.length,
                limit,
                look,
                palette,
              ), () => _output(tool, lines.take(limit).toList())),
            ),
          if (cut && limit > 0) Text('    … ${lines.length - limit} more lines (click to open)', style: _grey),
        ]),
      ],
    );
  }
}
