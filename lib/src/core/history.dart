import 'event_log.dart';

/// A provider-neutral message: `{role, content: [block, ...]}`.
///
/// Roles and blocks:
/// - `user`: `{type: text, text}`
/// - `assistant`: `{type: text, text}`, `{type: tool_call, id, name, input}`
/// - `tool`: `{type: tool_result, id, content, is_error}`
typedef Message = Map<String, Object?>;

/// Builds the model history from the event log: the path from the last entry
/// to the root, in order. Pure: same entries in, same messages out.
List<Message> deriveHistory(List<Entry> entries) {
  final messages = <Message>[];
  // Tool calls of one reply join that reply; their results form one `tool`
  // message after it, even though the log interleaves calls and results.
  List<Object?>? replyBlocks;
  List<Object?>? resultBlocks;

  for (final entry in _pathToLeaf(entries)) {
    final data = (entry['data'] as Map).cast<String, Object?>();
    switch (entry['type']) {
      case EntryType.user:
        messages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': data['text']},
          ],
        });
        replyBlocks = resultBlocks = null;
      case EntryType.assistant:
        final text = data['text'] as String? ?? '';
        replyBlocks = [
          if (text.isNotEmpty) {'type': 'text', 'text': text},
        ];
        resultBlocks = null;
        messages.add({'role': 'assistant', 'content': replyBlocks});
      case EntryType.toolCall:
        replyBlocks?.add({'type': 'tool_call', 'id': data['id'], 'name': data['name'], 'input': data['input']});
      case EntryType.toolResult:
        if (resultBlocks == null) {
          resultBlocks = [];
          messages.add({'role': 'tool', 'content': resultBlocks});
        }
        resultBlocks.add({
          'type': 'tool_result',
          'id': data['id'],
          'content': data['content'],
          'is_error': data['is_error'] ?? false,
        });
    }
  }
  return messages;
}

/// Entries from the root to the last entry, following `parent`.
List<Entry> _pathToLeaf(List<Entry> entries) {
  if (entries.isEmpty) return [];
  final byId = {for (final e in entries) e['id']: e};
  final path = <Entry>[];
  Entry? current = entries.last;
  while (current != null) {
    path.add(current);
    current = byId[current['parent']];
  }
  return path.reversed.toList();
}
