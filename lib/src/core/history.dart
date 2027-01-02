import 'event_log.dart';
import 'images.dart' show imageIds;

/// A provider-neutral message: `{role, content: [block, ...]}`.
///
/// Roles and blocks:
/// - `user`: `{type: text, text}`; `extension` names the extension that added the block to the prompt, if any
/// - `assistant`: `{type: text, text}`, `{type: tool_call, id, name, input}`
/// - `tool`: `{type: tool_result, id, content, is_error, images}`; `images` only when
///   there are any: `[{id, media_type, bytes}]`
typedef Message = Map<String, Object?>;

/// Starts the user message that holds a compaction summary.
const summaryPrefix = 'Summary of the earlier conversation:\n\n';

/// Starts the user message that holds the summary of a branch the user left.
const branchPrefix = 'The user went back to this point. Summary of what happened on the other branch:\n\n';

/// The result of a tool call that den did not finish.
const interruptedResult = 'interrupted: den stopped before this call finished; it may have run in part';

/// Builds the model history from the event log: the path from the last entry
/// to the root, in order, with each `compact` entry in place of its range.
/// Pure: same entries in, same messages out. For [images], see [messagesOf].
List<Message> deriveHistory(List<Entry> entries, {Set<String>? images}) =>
    messagesOf(compactedPath(entries), images: images);

/// The messages of [path], a list of entries in order (see [compactedPath]).
/// [images] are the ids of those that the log has: a note takes the place of any other. Null: all are there.
/// Fills [starts], if given, with the entry that began each message: null for one that stands for no entry.
List<Message> messagesOf(List<Entry> path, {Set<String>? images, List<Entry?>? starts}) {
  final messages = <Message>[];
  // Tool calls of one reply join that reply; their results form one `tool`
  // message after it, even though the log interleaves calls and results.
  List<Object?>? replyBlocks;
  List<Object?>? resultBlocks;

  for (final entry in path) {
    final data = (entry['data'] as Map).cast<String, Object?>();
    switch (entry['type']) {
      case EntryType.compact:
        messages.add({
          'role': 'user',
          'content': <Object?>[
            {'type': 'text', 'text': '$summaryPrefix${data['summary']}'},
          ],
        });
        replyBlocks = resultBlocks = null;
      case EntryType.branch:
        // Without a summary, the model needs not know of the other branch.
        if (data['summary'] == null) continue;
        messages.add({
          'role': 'user',
          'content': <Object?>[
            {'type': 'text', 'text': '$branchPrefix${data['summary']}'},
          ],
        });
        replyBlocks = resultBlocks = null;
      case EntryType.user:
        messages.add({
          'role': 'user',
          'content': <Object?>[
            {'type': 'text', 'text': data['text']},
          ],
        });
        replyBlocks = resultBlocks = null;
      case EntryType.message:
        final block = {'type': 'text', 'text': data['text'], 'extension': data['extension']};
        // It belongs to the prompt before it: roles must alternate.
        if (messages.lastOrNull case {'role': 'user', 'content': final List<Object?> prompt}) {
          prompt.add(block);
        } else {
          messages.add({
            'role': 'user',
            'content': <Object?>[block],
          });
        }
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
          'images': ?data['images'],
        });
    }
    if (starts != null && starts.length < messages.length) starts.add(entry);
  }
  _closeInterruptedCalls(messages, starts);
  if (images != null) _noteGoneImages(messages, images);
  _dropOldImages(messages);
  return messages;
}

/// The tool results in [messages] that have images.
Iterable<Map<Object?, Object?>> _resultsWithImages(List<Message> messages) => messages
    .where((m) => m['role'] == 'tool')
    .expand((m) => (m['content'] as List).cast<Map<Object?, Object?>>())
    .where((result) => result['images'] is List);

/// Leaves out the images that [there] does not have, with a note for the model: a request cannot hold them.
void _noteGoneImages(List<Message> messages, Set<String> there) {
  for (final result in _resultsWithImages(messages)) {
    final images = result['images'] as List;
    final kept = images.where((image) => imageIds([image]).any(there.contains)).toList();
    if (kept.length == images.length) continue;
    result['content'] = '${result['content']}\n[this image is gone; read it again if needed]';
    kept.isEmpty ? result.remove('images') : result['images'] = kept;
  }
}

/// A request holds at most 32 MB and 100 images at the strictest API; base64 adds a third.
const _maxImageBytes = 20 * 1024 * 1024;
const _maxImages = 80;

/// Leaves out old images that would make the request too large. All images
/// so far go at once, so the history before a new image rarely changes and the
/// prompt cache holds. The event log keeps them.
void _dropOldImages(List<Message> messages) {
  final kept = <Map<Object?, Object?>>[];
  var (bytes, count) = (0, 0);
  for (final result in _resultsWithImages(messages)) {
    final images = result['images'] as List;
    final size = images.fold(0, (sum, image) => sum + ((image as Map)['bytes'] as int? ?? 0));
    if (bytes + size > _maxImageBytes || count + images.length > _maxImages) {
      for (final old in kept) {
        old
          ..remove('images')
          ..['content'] = '${old['content']}\n[this image is no longer in the context; read it again if needed]';
      }
      kept.clear();
      (bytes, count) = (0, 0);
    }
    kept.add(result);
    bytes += size;
    count += images.length;
  }
}

/// Gives an error result to each tool call that has none, because den stopped
/// while it ran. Providers refuse a history with an unanswered call.
void _closeInterruptedCalls(List<Message> messages, List<Entry?>? starts) {
  for (var i = 0; i < messages.length; i++) {
    if (messages[i]['role'] != 'assistant') continue;
    final next = i + 1 < messages.length && messages[i + 1]['role'] == 'tool' ? messages[i + 1] : null;
    final results = next?['content'] as List<Object?>? ?? [];
    final answered = {for (final result in results.cast<Map>()) result['id']};
    final missing = [
      for (final block in (messages[i]['content'] as List).cast<Map>())
        if (block['type'] == 'tool_call' && !answered.contains(block['id']))
          {'type': 'tool_result', 'id': block['id'], 'content': interruptedResult, 'is_error': true},
    ];
    if (missing.isEmpty) continue;
    results.addAll(missing);
    if (next == null) {
      messages.insert(i + 1, {'role': 'tool', 'content': results});
      starts?.insert(i + 1, null);
    }
  }
}

/// The path from the root to the last entry, where each `compact` entry
/// `{from, to, summary}` stands in place of the entries `from` to `to`
/// (inclusive). A range can start at an earlier `compact` entry, so
/// compactions nest. A `compact` entry with a range not on the path is dropped.
List<Entry> compactedPath(List<Entry> entries) {
  final path = <Entry>[];
  for (final entry in pathTo(entries, entries.lastOrNull?['id'])) {
    if (entry['type'] != EntryType.compact) {
      path.add(entry);
      continue;
    }
    final data = entry['data'] as Map;
    final from = path.indexWhere((e) => e['id'] == data['from']);
    final to = path.indexWhere((e) => e['id'] == data['to']);
    if (from < 0 || to < from) continue;
    path.replaceRange(from, to + 1, [entry]);
  }
  return path;
}
