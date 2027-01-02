import 'dart:convert';

import '../core/control_characters.dart' show oneLine;

/// [tokens] in short form: `950`, `8.6k`, `200k`, `1M`. A whole number has no decimals.
String formatTokens(int tokens) {
  String short(double size, int decimals) => size.toStringAsFixed(decimals).replaceFirst(RegExp(r'\.0$'), '');
  return switch (tokens) {
    < 1000 => '$tokens',
    < 10000 => '${short(tokens / 1000, 1)}k',
    // From here the thousands round up to a million.
    < 999500 => '${short(tokens / 1000, 0)}k',
    _ => '${short(tokens / 1000000, 1)}M',
  };
}

/// The verb, the noun for one call and the noun for several.
typedef ToolWords = (String verb, String one, String many);

/// How the calls of each tool show, as the extensions say it: the `tools` of a `session` or `tools` message (ADR 0044).
class ToolFacts {
  ToolFacts(Object? tools) : _tools = tools is Map<Object?, Object?> ? tools : const {};

  /// Nothing is known: den has only its own rules.
  const ToolFacts.none() : _tools = const {};

  final Map<Object?, Object?> _tools;

  /// Whether the calls of [tool] always show at the left edge of their group.
  bool isTopLevel(String tool) => _of(tool, 'top_level') == true;

  /// Whether the result of a top-level call of [tool] starts open.
  bool startsOpen(String tool) => _of(tool, 'open') == true;

  Object? _of(String tool, String field) => switch (_tools[tool]) {
    final Map<Object?, Object?> facts => facts[field],
    _ => null,
  };

  /// Null: the extension named none.
  ToolWords? words(String tool) => switch (_of(tool, 'words')) {
    {'verb': final String verb, 'one': final String one, 'many': final String many} => (verb, one, many),
    _ => null,
  };

  /// The first template of [tool] whose arguments are all in [args], filled in. Null without one.
  String? subject(String tool, Map<Object?, Object?> args) => switch (_of(tool, 'subject')) {
    final List<Object?> templates => templates.map((t) => _filled('$t', args)).nonNulls.firstOrNull,
    _ => null,
  };
}

final _placeholder = RegExp(r'\{([^{}]+)\}');

/// [template] with the first line of an argument in the place of each `{name}`; null when one is missing or blank.
String? _filled(String template, Map<Object?, Object?> args) {
  final values = <String, String>{};
  for (final match in _placeholder.allMatches(template)) {
    final value = switch (args[match[1]]) {
      null => null,
      final String text => _firstLine(text),
      final other => jsonEncode(other),
    };
    if (value == null) return null;
    values[match[1]!] = value;
  }
  return template.replaceAllMapped(_placeholder, (match) => values[match[1]]!);
}

/// The words of the group summary for tools whose extension names none, by tool name. Tools with the
/// same verb and noun count together, as in pi-compact-tools.
const _groupLabels = <String, ToolWords>{
  'read': ('read', 'file', 'files'),
  'bash': ('ran', 'command', 'commands'),
  'edit': ('edited', 'file', 'files'),
  'write': ('wrote', 'file', 'files'),
  'grep': ('searched', 'pattern', 'patterns'),
  'find': ('searched', 'pattern', 'patterns'),
  'ls': ('listed', 'directory', 'directories'),
  'codemode': ('ran', 'script', 'scripts'),
  'present': ('showed', 'image', 'images'),
};

/// The summary of a tool group with calls of [names], in first-seen order:
/// `Read 2 files, searched 1 pattern, ran 1 command`.
String groupSummary(List<String> names, [ToolFacts facts = const ToolFacts.none()]) {
  final counts = <ToolWords, int>{};
  for (final name in names) {
    final label = facts.words(name) ?? _groupLabels[name] ?? ('called', 'tool', 'tools');
    counts[label] = (counts[label] ?? 0) + 1;
  }
  final text = [
    for (final MapEntry(key: (verb, one, many), value: n) in counts.entries) '$verb $n ${n == 1 ? one : many}',
  ].join(', ');
  return text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
}

/// The name of the skill that a call reads: the directory of its `SKILL.md`. Null for any other call.
String? skillOf(String name, Object? input) {
  if (name != 'read' || input is! Map) return null;
  final parts = '${input['path']}'.split(RegExp(r'[/\\]'));
  return parts.length > 1 && parts.last == 'SKILL.md' ? parts[parts.length - 2] : null;
}

/// What a call is about, as the call line shows it: the subject that its extension gives, else the path of a
/// file tool, `$ command` for bash (`& command` in the background), the pattern of a search, else the first text
/// argument, and the input as JSON when it has none.
String callArgument(String name, Object? input, [ToolFacts facts = const ToolFacts.none()]) {
  final args = input is Map ? input : const {};
  if (facts.subject(name, args) case final subject?) return subject;
  return switch ((name, args)) {
    ('bash', {'command': final String command, 'background': true}) => '& ${command.split('\n').first}',
    ('bash', {'command': final String command}) => '\$ ${command.split('\n').first}',
    ('bash', {'job': final int job}) => args['stop'] == true ? 'stop job $job' : 'job $job',
    (_, {'path': final String path}) => path,
    (_, {'pattern': final String pattern}) => pattern,
    _ => args.values.whereType<String>().map(_firstLine).nonNulls.firstOrNull ?? jsonEncode(input),
  };
}

/// The first line of [text] that is not blank, or null. The model wrote it, so it can have control characters.
String? _firstLine(String text) {
  final line = oneLine(text.trim().split('\n').first).trim();
  return line.isEmpty ? null : line;
}
