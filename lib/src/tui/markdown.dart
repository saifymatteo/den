import 'package:markdown/markdown.dart' as md;
import 'package:nocterm/nocterm.dart';

import 'copy_button.dart';
import 'copy_cell.dart';
import 'link.dart';
import 'long_column.dart';
import 'table.dart';
import 'theme.dart';

/// A markdown reply: headings without their `#`, `- ` bullets, inline code in color, links underlined and
/// open at a click, with the URL after them when the terminal may not open them ([LinkScope]), code blocks between two lines,
/// tables in a grid ([TableView]), and one blank line between blocks. A code block has a button above that
/// copies it, a table has its buttons in the border, and any other block is a [CopyCell].
///
/// Nocterm 0.9.0 has `MarkdownText`, but it keeps `## `, puts no blank line
/// after a list and has no way to change bullets; den renders on its own.
class Markdown extends StatelessComponent {
  const Markdown(this.data, {super.key, this.color, this.codeColor, this.onCopy});

  final String data;

  /// The color of plain text; null: that of the terminal.
  final Color? color;

  /// The color of code blocks as an extension gave it; null: the `good` one of the theme.
  final Object? codeColor;

  /// Gets what a button copies. With it each block has a blank line above, where its buttons show. Null: no
  /// buttons, and blank lines only between the blocks.
  final void Function(String text)? onCopy;

  static List<md.Node> _parse(String text) =>
      md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false).parse(text);

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final code = palette.colorOf(codeColor) ?? palette.good;
    final nodes = _parse(data);
    final onCopy = this.onCopy;
    final opensLinks = LinkScope.of(context);
    List<Component> blocksOf(String source, List<md.Node> nodes) =>
        _Blocks(palette, color, code, source, onCopy, opensLinks: opensLinks).blocks(nodes, 0);
    if (onCopy == null) {
      return LongColumn(
        children: [
          for (final (i, block) in blocksOf(data, nodes).indexed) ...[if (i > 0) _blank, block],
        ],
      );
    }
    final sources = _sources(nodes);
    bool hasButtons(List<md.Node> nodes) => switch (nodes) {
      [md.Element(tag: 'pre' || 'table')] => true,
      _ => false,
    };
    final reply = (label: 'copy reply', text: data);
    // Without any text, code blocks and tables offer the whole reply.
    final onlyButtons = sources.length > 1 && sources.every((s) => hasButtons(s.$2));
    return LongColumn(
      children: [
        for (final (source, nodes) in sources)
          if (LongColumn(
                children: [
                  for (final block in blocksOf(source, nodes)) ...[_blank, block],
                ],
              )
              case final part)
            if (hasButtons(nodes) && !onlyButtons)
              part
            else
              CopyCell(
                actions: () => [
                  if (!hasButtons(nodes)) (label: 'copy ${_kindOf(nodes)}', text: source),
                  if (sources.length > 1) reply,
                ],
                onCopy: onCopy,
                child: part,
              ),
      ],
    );
  }

  static const _blank = Text('');

  /// What the button of [nodes] calls them: a part can hold another one, so each label says how much it copies.
  static String _kindOf(List<md.Node> nodes) => switch (nodes) {
    [md.Element(tag: 'ul' || 'ol')] => 'list',
    [md.Element(tag: 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6')] => 'heading',
    [md.Element(tag: 'blockquote')] => 'quote',
    _ => 'text',
  };

  /// [nodes] by the part of [data] they come from. The parser gives no places,
  /// so each part of [splitBlocks] is parsed alone. When that does not give the
  /// same blocks, all of it is one part.
  List<(String, List<md.Node>)> _sources(List<md.Node> nodes) {
    String tag(md.Node node) => node is md.Element ? node.tag : '';
    final parts = <(String, List<md.Node>)>[];
    var at = 0;
    for (final source in splitBlocks(data)) {
      final alone = _parse(source);
      // A link definition gives no block.
      if (alone.isEmpty) continue;
      final end = at + alone.length;
      if (end > nodes.length || [for (var i = at; i < end; i++) tag(nodes[i]) == tag(alone[i - at])].contains(false)) {
        return [(data, nodes)];
      }
      parts.add((source, nodes.sublist(at, end)));
      at = end;
    }
    return at == nodes.length ? parts : [(data, nodes)];
  }
}

/// Whether [text] has a heading, a list, a quote, a code block or a table. Other text may be the output of a program,
/// where a `*` or a space at the start of a line is no markdown.
bool hasMarkdownBlocks(String text) => _blockStart.hasMatch(text);
final _blockStart = RegExp(
  r'^ {0,3}(#{1,6} +\S|[-*+] +\S|\d{1,9}[.)] +\S|> ?\S|`{3}|~{3}|\|?[ :]*-{3,}[ :]*\|)',
  multiLine: true,
);

/// [text] with a blank line around each line that is only a tag, such as `<skill name="grill">`. Else the markdown
/// after the tag, up to the next blank line, is a part of an HTML block.
String separateTags(String text) {
  final fence = RegExp(r'^\s*(`{3,}|~{3,})');
  String? open;
  final lines = <String>[];
  for (final line in text.split('\n')) {
    final mark = fence.firstMatch(line)?[1];
    if (open == null) {
      open = mark;
    } else if (mark != null && mark.startsWith(open) && line.trim() == mark) {
      open = null;
    }
    lines.addAll(open == null && _tag.hasMatch(line) ? ['', line, ''] : [line]);
  }
  return lines.join('\n');
}

final _tag = RegExp(r'^</?[A-Za-z][\w-]*(\s[^<>]*)?>\s*$');

/// The source of each top-level block of the markdown [text]: a paragraph, a
/// heading, a whole list, a quote, a code block or a table.
List<String> splitBlocks(String text) {
  final item = RegExp(r'^ {0,3}([-*+]|\d{1,9}[.)])(\s|$)');
  final heading = RegExp(r'^ {0,3}#{1,6}(\s|$)');
  final fence = RegExp(r'^\s*(`{3,}|~{3,})');
  final blocks = <List<String>>[[]];
  void next() {
    if (blocks.last.isNotEmpty) blocks.add([]);
  }

  String? open;
  var blank = false;
  for (final line in text.split('\n')) {
    if (open != null) {
      blocks.last.add(line);
      if (line.trim().startsWith(open) && line.trim().replaceAll(open[0], '').isEmpty) {
        open = null;
        if (!item.hasMatch(blocks.last.first)) next();
      }
      continue;
    }
    if (line.trim().isEmpty) {
      blank = true;
      if (blocks.last.isNotEmpty) blocks.last.add(line);
      continue;
    }
    final inList = blocks.last.isNotEmpty && item.hasMatch(blocks.last.first);
    final inQuote = blocks.last.isNotEmpty && blocks.last.first.startsWith('>');
    final indented = line.startsWith(RegExp(r' {2}|\t'));
    open = fence.firstMatch(line)?[1];
    final continues = inList && (item.hasMatch(line) || indented);
    final starts =
        blank || open != null || heading.hasMatch(line) || item.hasMatch(line) || (line.startsWith('>') && !inQuote);
    if (!continues && starts) next();
    blank = false;
    blocks.last.add(line);
    if (heading.hasMatch(line)) next();
  }
  return [
    for (final block in blocks)
      if (block.join('\n').trimRight() case final source when source.isNotEmpty) source,
  ];
}

/// Turns markdown nodes into one component per block.
class _Blocks {
  _Blocks(this.palette, this.color, this.codeColor, this.source, this.onCopy, {required this.opensLinks});
  final Palette palette;

  /// The color of plain text; null: that of the terminal.
  final Color? color;

  /// The color of code blocks.
  final Color codeColor;

  /// The markdown that the nodes come from.
  final String source;
  final void Function(String text)? onCopy;

  /// Whether the terminal opens links, so that their URLs need not show.
  final bool opensLinks;

  List<Component> blocks(List<md.Node> nodes, int depth) => [for (final node in nodes) ?block(node, depth)];

  Component text(List<InlineSpan> spans) => RichText(
    text: TextSpan(
      style: TextStyle(color: color),
      children: spans,
    ),
  );

  Component? block(md.Node node, int depth) {
    if (node is md.Text) {
      final html = node.text.trim();
      if (html.isEmpty) return null;
      return _tag.hasMatch(html) ? Text(html, style: TextStyle(color: palette.dim)) : text([TextSpan(text: html)]);
    }
    if (node is! md.Element) return null;
    switch (node.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.parse(node.tag.substring(1));
        // Without the `#`, the style tells the levels apart: underlined and bold, bold, then neither.
        final style = TextStyle(
          color: palette.accent,
          fontWeight: level <= 2 ? FontWeight.bold : null,
          decoration: level == 1 ? TextDecoration.underline : null,
        );
        return RichText(
          text: TextSpan(style: style, children: inline(node.children)),
        );
      case 'p':
        return text(inline(node.children));
      case 'pre':
        final code = node.textContent.replaceFirst(RegExp(r'\n$'), '');
        final lang = (node.children?.firstOrNull as md.Element?)?.attributes['class']?.replaceFirst('language-', '');
        return LongColumn(
          children: [
            CodeHeader(label: lang ?? 'code', code: code, onCopy: onCopy),
            for (final line in code.split('\n')) Text(line, style: TextStyle(color: codeColor)),
            Divider(color: palette.line),
          ],
        );
      case 'ul' || 'ol':
        return list(node, depth);
      case 'blockquote':
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('│ ', style: TextStyle(color: palette.dim)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: blocks(node.children ?? const [], depth),
              ),
            ),
          ],
        );
      case 'hr':
        return Text('─' * 40, style: TextStyle(color: palette.dim));
      case 'table':
        return table(node);
      default:
        return text(inline([node]));
    }
  }

  Component table(md.Element node) {
    final rows = [
      for (final section in (node.children ?? const []).whereType<md.Element>())
        for (final row in (section.children ?? const []).whereType<md.Element>())
          (row.children ?? const []).whereType<md.Element>().toList(),
    ];
    final texts = [
      for (final row in rows) [for (final cell in row) cell.textContent.trim()],
    ];
    String csv(String cell) => cell.contains(RegExp('[",\n]')) ? '"${cell.replaceAll('"', '""')}"' : cell;
    final cells = [
      for (final row in rows) [for (final cell in row) inline(cell.children)],
    ];
    return TableView(
      header: cells.first,
      rows: cells.sublist(1),
      aligns: [
        for (final cell in rows.first)
          switch (cell.attributes['align']) {
            'right' => TextAlign.right,
            'center' => TextAlign.center,
            _ => TextAlign.left,
          },
      ],
      actions: [
        (label: 'copy table', text: source),
        (label: 'TSV', text: texts.map((row) => row.join('\t')).join('\n')),
        (label: 'CSV', text: texts.map((row) => row.map(csv).join(',')).join('\n')),
      ],
      onCopy: onCopy,
      color: color,
    );
  }

  static const _blocksInItem = {'p', 'pre', 'table', 'blockquote', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

  /// The parts of a list item under each other: its text, and blocks such as a code block.
  List<Component> itemParts(List<md.Node> nodes) {
    final parts = <Component>[];
    var own = <md.Node>[];
    void endText() {
      if (own.isNotEmpty) parts.add(text(inline(own)));
      own = [];
    }

    for (final node in nodes) {
      if (node is md.Element && _blocksInItem.contains(node.tag)) {
        endText();
        if (block(node, 0) case final part?) parts.add(part);
      } else {
        own.add(node);
      }
    }
    endText();
    return parts;
  }

  /// A list: one row per item, the marker (`- ` or `1. `) in the bullet
  /// color, the item text wrapped under itself. A nested list indents 4.
  Component list(md.Element node, int depth) {
    final ordered = node.tag == 'ol';
    var number = int.tryParse(node.attributes['start'] ?? '') ?? 1;
    final rows = <Component>[];
    for (final item in (node.children ?? const []).whereType<md.Element>()) {
      final marker = ordered ? '${number++}. ' : '- ';
      final children = item.children ?? const <md.Node>[];
      final nested = children.whereType<md.Element>().where((e) => e.tag == 'ul' || e.tag == 'ol');
      final own = children.where((c) => !nested.contains(c)).toList();
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${'    ' * depth}$marker', style: TextStyle(color: palette.accent)),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: itemParts(own)),
            ),
          ],
        ),
      );
      for (final sub in nested) {
        rows.add(list(sub, depth + 1));
      }
    }
    return LongColumn(children: rows);
  }

  /// The spans of [nodes]. Inside a link, [target] is what it opens.
  List<InlineSpan> inline(List<md.Node>? nodes, [String? target]) => [
    for (final node in nodes ?? const <md.Node>[])
      if (node is md.Text) TextSpan(text: node.text) else if (node is md.Element) ...element(node, target),
  ];

  /// [color], for text that opens [target].
  static Color _linked(Color color, String? target) => target == null ? color : LinkColor(color, target);

  List<InlineSpan> link(md.Element node) {
    final href = node.attributes['href'] ?? '';
    final target = linkTarget(href);
    final isText = href == node.textContent || href == 'mailto:${node.textContent}';
    return [
      TextSpan(
        style: TextStyle(color: _linked(palette.link, target), decoration: TextDecoration.underline),
        children: inline(node.children, target),
      ),
      if (href.isNotEmpty && !isText && !(opensLinks && target != null && node.textContent.trim().isNotEmpty))
        TextSpan(
          text: ' ($href)',
          style: TextStyle(color: _linked(palette.dim, target)),
        ),
    ];
  }

  List<InlineSpan> element(md.Element node, [String? target]) => switch (node.tag) {
    'strong' => [
      TextSpan(
        style: const TextStyle(fontWeight: FontWeight.bold),
        children: inline(node.children, target),
      ),
    ],
    'em' => [
      TextSpan(
        style: const TextStyle(fontStyle: FontStyle.italic),
        children: inline(node.children, target),
      ),
    ],
    'del' => [
      TextSpan(
        style: const TextStyle(decoration: TextDecoration.lineThrough),
        children: inline(node.children, target),
      ),
    ],
    'code' => [
      TextSpan(
        text: node.textContent,
        style: TextStyle(color: _linked(palette.code, target)),
      ),
    ],
    'a' => link(node),
    'br' => [const TextSpan(text: '\n')],
    'img' => [
      TextSpan(
        text: '[image: ${node.attributes['alt'] ?? ''}]',
        style: TextStyle(color: _linked(palette.dim, target)),
      ),
    ],
    _ => inline(node.children, target),
  };
}
