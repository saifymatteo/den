import 'package:markdown/markdown.dart' as md;
import 'package:nocterm/nocterm.dart';

import 'copy_cell.dart' show CopyAction;

/// The colors of a markdown reply. The defaults are pi's dark theme
/// (`mdHeading`, `mdCode`, `mdListBullet`, `mdLink`, `mdCodeBlock`, `muted`),
/// converted from okhsl.
class MarkdownColors {
  const MarkdownColors({
    this.heading = const Color(0xcd9a22),
    this.code = const Color(0xa798d7),
    this.bullet = const Color(0xa798d7),
    this.link = const Color(0x69add0),
    this.codeBlock = const Color(0x68b78d),
    this.muted = const Color(0x9da5a9),
  });

  final Color heading, code, bullet, link, codeBlock, muted;
}

/// A markdown reply as pi renders it: headings without their `#` (from h3
/// on, with it), `- ` bullets, inline code in color, links underlined with
/// the URL after them when it differs from the text, code blocks between
/// their fences, and one blank line between blocks.
///
/// Nocterm 0.9.0 has `MarkdownText`, but it keeps `## `, puts no blank line
/// after a list and has no way to change bullets; den renders on its own.
class Markdown extends StatelessComponent {
  const Markdown(this.data, {super.key, this.colors = const MarkdownColors(), this.cell});

  final String data;
  final MarkdownColors colors;

  /// Wraps each block, with what a user can copy of it. Null: no wrapper.
  final Component Function(Component block, List<CopyAction> actions)? cell;

  static List<md.Node> _parse(String text) =>
      md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false).parse(text);

  @override
  Component build(BuildContext context) {
    final nodes = _parse(data);
    if (cell == null) return _column(nodes);
    final cells = [for (final (source, nodes) in _sources(nodes)) cell!(_column(nodes), _actions(source, nodes))];
    return _spaced(cells);
  }

  Component _column(List<md.Node> nodes) => _spaced(_Blocks(colors).blocks(nodes, 0));

  static Component _spaced(List<Component> blocks) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final (i, block) in blocks.indexed) ...[if (i > 0) const Text(''), block],
    ],
  );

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

  static List<CopyAction> _actions(String source, List<md.Node> nodes) => switch (nodes) {
    [final md.Element code] when code.tag == 'pre' => [
      (label: 'copy', text: code.textContent.replaceFirst(RegExp(r'\n$'), '')),
    ],
    [final md.Element table] when table.tag == 'table' => [
      (label: 'copy', text: source),
      (label: 'TSV', text: _Blocks._rows(table).map((row) => row.join('\t')).join('\n')),
      (label: 'CSV', text: _Blocks._rows(table).map((row) => row.map(_csv).join(',')).join('\n')),
    ],
    _ => [(label: 'copy', text: source)],
  };

  static String _csv(String cell) => cell.contains(RegExp('[",\n]')) ? '"${cell.replaceAll('"', '""')}"' : cell;
}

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
  _Blocks(this.colors);
  final MarkdownColors colors;

  List<Component> blocks(List<md.Node> nodes, int depth) => [for (final node in nodes) ?block(node, depth)];

  Component? block(md.Node node, int depth) {
    if (node is md.Text) return node.text.trim().isEmpty ? null : RichText(text: TextSpan(text: node.text));
    if (node is! md.Element) return null;
    switch (node.tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final level = int.parse(node.tag.substring(1));
        final style = TextStyle(
          color: colors.heading,
          fontWeight: FontWeight.bold,
          decoration: level == 1 ? TextDecoration.underline : null,
        );
        return RichText(
          text: TextSpan(
            style: style,
            children: [
              if (level >= 3) TextSpan(text: '${'#' * level} '),
              ...inline(node.children),
            ],
          ),
        );
      case 'p':
        return RichText(text: TextSpan(children: inline(node.children)));
      case 'pre':
        final code = node.textContent.replaceFirst(RegExp(r'\n$'), '');
        final lang = (node.children?.firstOrNull as md.Element?)?.attributes['class']?.replaceFirst('language-', '');
        final fence = TextStyle(color: colors.muted);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('```${lang ?? ''}', style: fence),
            for (final line in code.split('\n')) Text('  $line', style: TextStyle(color: colors.codeBlock)),
            Text('```', style: fence),
          ],
        );
      case 'ul' || 'ol':
        return list(node, depth);
      case 'blockquote':
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('│ ', style: TextStyle(color: colors.muted)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: blocks(node.children ?? const [], depth),
              ),
            ),
          ],
        );
      case 'hr':
        return Text('─' * 40, style: TextStyle(color: colors.muted));
      case 'table':
        // Rare in replies: the rows as plain lines, cells split by │.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final row in _rows(node))
              Text(
                row.join(' │ '),
                style: row == _rows(node).first ? const TextStyle(fontWeight: FontWeight.bold) : null,
              ),
          ],
        );
      default:
        return RichText(text: TextSpan(children: inline([node])));
    }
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
      // A loose item wraps its text in <p>; take the inline content either way.
      final content = <md.Node>[
        for (final c in own) ...(c is md.Element && c.tag == 'p' ? c.children ?? const <md.Node>[] : [c]),
      ];
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${'    ' * depth}$marker', style: TextStyle(color: colors.bullet)),
            Expanded(
              child: RichText(text: TextSpan(children: inline(content))),
            ),
          ],
        ),
      );
      for (final sub in nested) {
        rows.add(list(sub, depth + 1));
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  List<InlineSpan> inline(List<md.Node>? nodes) => [
    for (final node in nodes ?? const <md.Node>[])
      if (node is md.Text) TextSpan(text: node.text) else if (node is md.Element) ...element(node),
  ];

  List<InlineSpan> element(md.Element node) => switch (node.tag) {
    'strong' => [
      TextSpan(
        style: const TextStyle(fontWeight: FontWeight.bold),
        children: inline(node.children),
      ),
    ],
    'em' => [
      TextSpan(
        style: const TextStyle(fontStyle: FontStyle.italic),
        children: inline(node.children),
      ),
    ],
    'del' => [
      TextSpan(
        style: const TextStyle(decoration: TextDecoration.lineThrough),
        children: inline(node.children),
      ),
    ],
    'code' => [
      TextSpan(
        text: node.textContent,
        style: TextStyle(color: colors.code),
      ),
    ],
    'a' => [
      TextSpan(
        style: TextStyle(color: colors.link, decoration: TextDecoration.underline),
        children: inline(node.children),
      ),
      if (node.attributes['href'] case final href?
          when href != node.textContent && 'mailto:${node.textContent}' != href)
        TextSpan(
          text: ' ($href)',
          style: TextStyle(color: colors.muted),
        ),
    ],
    'br' => [const TextSpan(text: '\n')],
    'img' => [
      TextSpan(
        text: '[image: ${node.attributes['alt'] ?? ''}]',
        style: TextStyle(color: colors.muted),
      ),
    ],
    _ => inline(node.children),
  };

  static List<List<String>> _rows(md.Element table) => [
    for (final section in (table.children ?? const []).whereType<md.Element>())
      for (final row in (section.children ?? const []).whereType<md.Element>())
        [for (final cell in (row.children ?? const []).whereType<md.Element>()) cell.textContent.trim()],
  ];
}
