import 'package:nocterm/nocterm.dart';
import 'package:val_highlight/advanced.dart';
import 'package:val_highlight/languages/all.dart';

import 'long_column.dart';
import 'theme.dart';

/// Markdown that can start with fields between two lines `---`, as a skill does. Without this rule, the last field
/// is a heading.
final markdownFile = markdownLanguage.extend(
  rules: const [
    RegionRule(
      begin: r'(?<![\s\S])---[ \t]*(?=\n(?:.*\n)*?---[ \t]*(?:\n|$))',
      end: r'^---[ \t]*$',
      beginScope: Scopes.punctuation,
      endScope: Scopes.punctuation,
      embed: yamlLanguage,
    ),
  ],
);

/// Without a fallback: a code block without a language stays plain. The last language of a name counts.
final _languages = LanguageRegistry([...allLanguages, markdownFile]);

/// The language of the file at [path] by its name, or null when den knows none.
Grammar? languageOf(String path) {
  final language = _languages.forFileName(path);
  return language == plainTextLanguage ? null : language;
}

/// The text of a file in the colors of its [language]. It keeps each sign and each line, also in Markdown,
/// because the user compares it with the file.
class SourceText extends StatelessComponent {
  const SourceText(this.text, {super.key, required this.language, this.onBand = true});

  final String text;
  final Grammar language;

  /// Whether it stands on a band. If not, plain text keeps the color of the terminal, as in replies.
  final bool onBand;

  /// A longer text or line, such as a minified script, has one color: Nocterm measures each colored part on each
  /// frame.
  static const _maxText = 512 * 1024, _maxLine = 1000;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final plain = TextStyle(color: onBand ? palette.bandText : null);
    if (text.length > _maxText) return Text(text, style: plain);
    final result = Highlighter(registry: _languages).highlight(text, language: language);
    final styles = [
      for (var stack = 0; stack < result.scopes.stackCount; stack++)
        _styleOf(result.scopes.scopeOf(stack), palette, plain) ?? plain,
    ];
    final bullet = TextStyle(color: palette.accent);

    Component line(int index) {
      final (start, end) = (result.lineStart(index), result.lineEnd(index));
      if (end - start > _maxLine) return Text(text.substring(start, end), style: plain);
      final parts = <TextSpan>[];
      result.forEachSegment(index, (from, to, stack) {
        final part = text.substring(from, to);
        final isBullet = language == markdownFile && from == start && _bullet.hasMatch(part);
        parts.add(TextSpan(text: part, style: isBullet ? bullet : styles[stack]));
      });
      return RichText(text: TextSpan(children: parts));
    }

    return LongColumn(children: [for (var i = 0; i < result.lineCount; i++) line(i)]);
  }

  static final _bullet = RegExp(r'^\s*([-*+]|\d+[.)])$');

  /// The style of a [scope] such as `string.escape`; null for [plain] text.
  static TextStyle? _styleOf(String? scope, Palette palette, TextStyle plain) => switch (scope?.split('.').first) {
    'comment' || 'punctuation' => TextStyle(color: palette.dim),
    'quote' => TextStyle(color: palette.dim, fontStyle: FontStyle.italic),
    'string' || 'regexp' || 'addition' => TextStyle(color: palette.good),
    'number' || 'literal' || 'code' => TextStyle(color: palette.code),
    'keyword' || 'tag' => TextStyle(color: palette.accent),
    'type' || 'property' || 'attribute' => TextStyle(color: palette.info),
    'function' => TextStyle(color: palette.link),
    'meta' => TextStyle(color: palette.warning),
    'heading' => TextStyle(color: palette.accent, fontWeight: FontWeight.bold),
    'link' => TextStyle(color: palette.link, decoration: TextDecoration.underline),
    'strong' => TextStyle(color: plain.color, fontWeight: FontWeight.bold),
    'emphasis' => TextStyle(color: plain.color, fontStyle: FontStyle.italic),
    'deletion' => TextStyle(color: palette.bad),
    _ => null,
  };
}
