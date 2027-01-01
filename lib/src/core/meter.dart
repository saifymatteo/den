import 'dart:convert';
import 'dart:math' show max;

import 'event_log.dart';
import 'history.dart';

/// Tokens in use against the context window: `{used, limit}`.
///
/// The usage of the last provider reply is the size of the history up to and
/// including that reply. Entries appended after it (tool results, a new
/// prompt) add an estimate. Without any usage, everything is estimated.
/// A `compact` entry resets used to an estimate of the compacted history: the
/// summary plus the kept entries. The usage before it corrects that estimate,
/// because code takes more tokens than plain text, and the system prompt and
/// the tools, which are not in the log, stay in the context.
/// [entries] is one branch, in order. Pure: same entries in, same numbers out.
Map<String, int> meter(List<Entry> entries, int contextWindow) {
  var used = 0;
  // Tool calls follow their reply in the log; a measured reply counts them.
  var measured = false;
  // The estimate of all entries so far, to compare with the usage.
  var estimated = 0;
  // Tokens of the system prompt and the tools: what the first usage has above the estimate.
  int? fixed;
  for (final (i, entry) in entries.indexed) {
    // Both can stand between a reply and its tool calls.
    if (entry['type'] == EntryType.record || entry['type'] == EntryType.model) continue;
    if (entry['type'] == EntryType.compact) {
      final before = estimated;
      estimated = compactedPath(entries.sublist(0, i + 1)).fold(0, (sum, e) => sum + estimateTokens(e));
      final overhead = fixed ?? 0;
      final correction = before == 0 ? 1.0 : max(1.0, (used - overhead) / before);
      used = overhead + (estimated * correction).round();
      measured = false;
      continue;
    }
    estimated += estimateTokens(entry);
    final usage = (entry['data'] as Map)['usage'];
    if (entry['type'] == EntryType.assistant && usage is Map) {
      used = _usageTokens(usage);
      fixed ??= max(0, used - estimated);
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
    EntryType.user || EntryType.assistant || EntryType.message => data['text'] as String? ?? '',
    EntryType.toolCall => '${data['name']}${jsonEncode(data['input'])}',
    EntryType.toolResult => data['content'] as String? ?? '',
    EntryType.compact => '$summaryPrefix${data['summary']}',
    EntryType.branch when data['summary'] != null => '$branchPrefix${data['summary']}',
    _ => '',
  };
  final images = data['images'];
  return estimateText(text) + (images is List ? images.length * _imageTokens : 0);
}

int estimateText(String text) => (text.length + 3) ~/ 4;

/// About what Claude counts for an image of 1100 x 1100 pixels; larger ones cost little more.
const _imageTokens = 1600;

int _usageTokens(Map usage) => const [
  'input',
  'output',
  'cache_read',
  'cache_write',
].fold(0, (sum, key) => sum + ((usage[key] as num?)?.toInt() ?? 0));
