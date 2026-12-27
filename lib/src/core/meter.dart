import 'dart:convert';

import 'event_log.dart';
import 'history.dart';

/// Tokens in use against the context window: `{used, limit}`.
///
/// The usage of the last provider reply is the size of the history up to and
/// including that reply. Entries appended after it (tool results, a new
/// prompt) add an estimate. Without any usage, everything is estimated.
/// A `compact` entry resets used to an estimate of the compacted history:
/// the summary plus the kept entries.
/// Pure: same entries in, same numbers out.
Map<String, int> meter(List<Entry> entries, int contextWindow) {
  var used = 0;
  // Tool calls follow their reply in the log; a measured reply counts them.
  var measured = false;
  for (final (i, entry) in entries.indexed) {
    if (entry['type'] == EntryType.compact) {
      used = compactedPath(entries.sublist(0, i + 1)).fold(0, (sum, e) => sum + estimateTokens(e));
      measured = false;
      continue;
    }
    final usage = (entry['data'] as Map)['usage'];
    if (entry['type'] == EntryType.assistant && usage is Map) {
      used = _usageTokens(usage);
      measured = true;
    } else if (entry['type'] == EntryType.toolCall && measured) {
      continue;
    } else {
      used += estimateTokens(entry);
      if (entry['type'] != EntryType.toolCall) measured = false;
    }
  }
  return {'used': used, 'limit': contextWindow};
}

/// Rough token count of one entry: one token per 4 characters of its content.
/// Entries the model never sees count 0.
int estimateTokens(Entry entry) {
  final data = entry['data'] as Map;
  final text = switch (entry['type']) {
    EntryType.user || EntryType.assistant => data['text'] as String? ?? '',
    EntryType.toolCall => '${data['name']}${jsonEncode(data['input'])}',
    EntryType.toolResult => data['content'] as String? ?? '',
    EntryType.compact => '$summaryPrefix${data['summary']}',
    _ => '',
  };
  final images = data['images'];
  return (text.length + 3) ~/ 4 + (images is List ? images.length * _imageTokens : 0);
}

/// About what Claude counts for an image of 1100 x 1100 pixels; larger ones cost little more.
const _imageTokens = 1600;

int _usageTokens(Map usage) => const [
  'input',
  'output',
  'cache_read',
  'cache_write',
].fold(0, (sum, key) => sum + ((usage[key] as num?)?.toInt() ?? 0));
