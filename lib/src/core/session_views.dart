/// What clients see of a session, made from its log. Pure functions.
library;

import 'dart:convert';

import 'event_log.dart';
import 'extensions.dart' show Tool;
import 'history.dart';
import 'meter.dart';

/// Whether the user typed the prompt in [data]; false for one of an extension, such as a report.
bool isTyped(Map<Object?, Object?> data) =>
    data['from'] == null || '${data['label']}'.startsWith('/') || isRequest(data);

/// Whether an extension sent the prompt in [data], but all of it is what the user typed, as the first prompt of a
/// session that it opened.
bool isRequest(Map<Object?, Object?> data) =>
    data['request'] != null && data['request'] == (data['label'] ?? data['text']);

/// The first prompt in [entries] that the user typed, as clients show it. Null before one.
String? firstTyped(Iterable<Entry> entries) {
  final prompts = entries.where((e) => e['type'] == EntryType.user).map((e) => e['data'] as Map);
  final first = prompts.where(isTyped).firstOrNull;
  return (first?['label'] ?? first?['text']) as String?;
}

/// What `/tree` can go to in [entries], over all branches: `{nodes, leaf}` of the `tree` message.
/// [leaf] is the id of the last entry of the active branch.
Map<String, Object?> treeOf(Iterable<Entry> entries, String? leaf) {
  final calls = <Object?, Map<Object?, Object?>>{};
  final nodes = <Map<String, Object?>>[];
  // The entry that stands for each entry that is no node: its nearest ancestor that is one.
  final standIn = <Object?, Object?>{};
  for (final entry in entries) {
    final data = entry['data'] as Map;
    if (entry['type'] == EntryType.toolCall) calls[data['id']] = data;
    final (String, Object?)? shown = switch (entry['type']) {
      EntryType.user => (isTyped(data) ? 'prompt' : 'note', data['label'] ?? data['text']),
      EntryType.assistant when '${data['text'] ?? ''}'.trim().isNotEmpty => ('reply', data['text']),
      // A call and its result are one step.
      EntryType.toolResult => ('tool', jsonEncode(calls[data['id']]?['input'])),
      EntryType.compact => ('compact', data['summary']),
      EntryType.branch when data['summary'] != null => ('branch', data['summary']),
      _ => null,
    };
    final parent = standIn[entry['parent']];
    standIn[entry['id']] = shown == null ? parent : entry['id'];
    if (shown == null) continue;
    final text = '${shown.$2}'.trim();
    nodes.add({
      'id': entry['id'],
      'parent': parent,
      'kind': shown.$1,
      'text': text.length > 300 ? text.substring(0, 300) : text,
      if (shown.$1 == 'tool') 'tool': calls[data['id']]?['name'],
    });
  }
  return {'nodes': nodes, 'leaf': standIn[leaf]};
}

/// Text that [extension] gives to the model, with a [title] when it is one of several parts.
typedef Contribution = ({String extension, String? title, String text});

/// What the `before_turn` handlers add: to the [system] prompt, and as [messages] at this point of the conversation.
typedef TurnContext = ({List<Contribution> system, List<Contribution> messages});

/// Before any handler answered.
const TurnContext noContext = (system: [], messages: []);

/// All that the model gets, as the `parts` of the `context` message: the [system] prompt and the [tools] by
/// extension, then the conversation of [path], the active branch, by kind. A message of an extension is a part of its
/// own, in its place: the kinds start again after it. [next] are the messages that the next turn will add.
/// The texts are Markdown, with the JSON of tools in code blocks; only the output of tools is `plain`.
List<Map<String, Object?>> contextParts({
  required List<Contribution> system,
  required Iterable<Tool> tools,
  required List<Entry> path,
  List<Contribution> next = const [],
}) {
  final parts = <Map<String, Object?>>[];
  void add(String title, String text, {int? tokens, bool plain = false}) {
    if (text.isEmpty) return;
    parts.add({'title': title, 'text': text, 'tokens': tokens ?? estimateText(text), if (plain) 'plain': true});
  }

  for (final part in system) {
    add(['system', part.extension, ?part.title].join(' · '), part.text);
  }
  final byExtension = <String, List<Tool>>{};
  for (final tool in tools) {
    byExtension.putIfAbsent(tool.run.extension.name, () => []).add(tool);
  }
  String json(Object? value) => '```json\n${const JsonEncoder.withIndent('  ').convert(value)}\n```';
  for (final MapEntry(key: extension, value: list) in byExtension.entries) {
    add(
      'tools · $extension (${list.length})',
      [for (final t in list) '## ${t.name}\n\n${t.description}\n\n${json(t.parameters)}'].join('\n\n'),
      tokens: list.fold<int>(0, (sum, t) => sum + estimateText(jsonEncode(t.schema))),
    );
  }

  // The conversation as derived for the next call: the entries between two messages of extensions, by kind.
  var between = <Entry>[];
  void addEntries(String title, String type, String Function(Map<Object?, Object?> data) text, {bool plain = false}) {
    final entries = between.where((e) => e['type'] == type).toList();
    add(
      '$title (${entries.length})',
      [for (final e in entries) text(e['data'] as Map)].where((t) => t.isNotEmpty).join('\n\n───\n\n'),
      tokens: entries.fold<int>(0, (sum, e) => sum + estimateTokens(e)),
      plain: plain,
    );
  }

  void addBetween() {
    addEntries('summary of what came before', EntryType.compact, (d) => '${d['summary']}');
    addEntries('summary of other branches', EntryType.branch, (d) => '${d['summary'] ?? ''}');
    addEntries('prompts', EntryType.user, (d) => '${d['text']}');
    addEntries('replies', EntryType.assistant, (d) => '${d['text']}');
    addEntries('tool calls', EntryType.toolCall, (d) => '## ${d['name']}\n\n${json(d['input'])}');
    addEntries('tool results', EntryType.toolResult, (d) {
      final images = d['images'];
      return '${d['content']}${images is List ? '\n[${images.length} images]' : ''}';
    }, plain: true);
    between = [];
  }

  for (final entry in compactedPath(path)) {
    if (entry['type'] != EntryType.message) {
      between.add(entry);
      continue;
    }
    addBetween();
    final data = entry['data'] as Map;
    add('message · ${data['extension']}', '${data['text']}');
  }
  addBetween();
  for (final message in next) {
    add('message · ${message.extension}', message.text);
  }
  return parts;
}

/// The data of the `compact` entry that ends [path], with what clients show of it: the used tokens `before` and
/// `after`, and how many `prompts` and `tool_calls` the summary replaced. All of it comes from the log, so a resumed
/// session shows the same as the live one.
Map<String, Object?> compactionOf(List<Entry> path) {
  final data = (path.last['data'] as Map).cast<String, Object?>();
  final earlier = path.sublist(0, path.length - 1);
  final replaced = compactedPath(earlier);
  final from = replaced.indexWhere((e) => e['id'] == data['from']);
  final to = replaced.indexWhere((e) => e['id'] == data['to']);
  // [compactedPath] drops such an entry too.
  if (from < 0 || to < from) return data;
  int count(String type) => replaced.getRange(from, to + 1).where((e) => e['type'] == type).length;
  int used(List<Entry> entries) => meter(entries, 0)['used']!;
  return {
    ...data,
    'before': used(earlier),
    'after': used(path),
    'prompts': count(EntryType.user),
    'tool_calls': count(EntryType.toolCall),
  };
}
