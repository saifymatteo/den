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

/// `[verb, one, many]` of the group summary, by tool name. Tools with the
/// same verb and noun count together, as in pi-compact-tools.
const _groupLabels = {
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
String groupSummary(List<String> names) {
  final counts = <(String, String, String), int>{};
  for (final name in names) {
    final label = _groupLabels[name] ?? ('called', 'tool', 'tools');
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

/// The main argument of a call, as the call line shows it: the path of a
/// file tool, `$ command` for bash (`& command` in the background), the pattern of a search, else the first text
/// argument, and the input as JSON when it has none.
String callArgument(String name, Object? input) {
  final args = input is Map ? input : const {};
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
