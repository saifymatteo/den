import 'tui/widgets.dart' show passedTime;

/// The [list] of a `command_end` message as text, for a client without a screen: a line for each row, under the name of
/// its group.
String listText(Map<Object?, Object?> list) {
  final rows = (list['rows'] as List).cast<Map<Object?, Object?>>();
  if (rows.isEmpty) return '${list['empty'] ?? ''}';
  final lines = <String>[];
  Object? group;
  for (final row in rows) {
    if (row['group'] != group) lines.add('${group = row['group']}');
    lines.add('${group == null ? '' : '  '}${_rowText(row)}');
  }
  return lines.join('\n');
}

String _rowText(Map<Object?, Object?> row) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final end = [
    for (final value in ((row['values'] as List?) ?? const []).cast<Map<Object?, Object?>>()) value['text'],
    if (row['since'] case final int since) passedTime(Duration(milliseconds: now > since ? now - since : 0)),
    if (row['bar'] case final num share) '${(share * 100).round()}%',
  ].join(' ');
  final start = [?row['mark'], ?row['label']].join(' ');
  return [start, end].where((part) => part.isNotEmpty).join('  ');
}
