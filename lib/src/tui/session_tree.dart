/// A session that `/resume` shows, from the `sessions` message. [kind] says what it is to its [parent]: null for one that
/// an extension opened from there.
typedef SessionNode = ({String id, String label, String? ts, String? parent, String? kind});

/// The sessions as a tree, from top to bottom: each one with the lines in front of it. A fork stands under its original
/// and a subagent under the session that started it. The place of a group is that of its member that was used last. A
/// fork without its original stands at the top level; a subagent without its parent is left out.
List<(SessionNode, String lines)> sessionRows(List<SessionNode> sessions) {
  final byId = {for (final s in sessions) s.id: s};
  bool isLost(SessionNode s) => s.kind == 'subagent' && !byId.containsKey(s.parent);
  // Without one subagent, those that it started have no parent either.
  while (byId.values.any(isLost)) {
    byId.removeWhere((_, s) => isLost(s));
  }
  final children = <String?, List<SessionNode>>{};
  for (final s in byId.values) {
    children.putIfAbsent(byId[s.parent]?.id, () => []).add(s);
  }

  /// The group of each of the sessions under [parent], as rows, the one used last first.
  List<List<(SessionNode, String)>> groupsUnder(String? parent) {
    final groups = <({String used, List<(SessionNode, String)> rows})>[];
    for (final s in children[parent] ?? const <SessionNode>[]) {
      final below = groupsUnder(s.id);
      final rows = [
        (s, ''),
        for (final (i, group) in below.indexed)
          for (final (at, (member, lines)) in group.indexed)
            (member, '${_branch(first: at == 0, last: i == below.length - 1)}$lines'),
      ];
      final used = rows.map((row) => row.$1.ts ?? '').reduce((a, b) => a.compareTo(b) > 0 ? a : b);
      groups.add((used: used, rows: rows));
    }
    groups.sort((a, b) => b.used.compareTo(a.used));
    return [for (final group in groups) group.rows];
  }

  return [for (final group in groupsUnder(null)) ...group];
}

/// The lines before a row of a group: the [first] row has the branch, the others go past it. [last]: no group follows.
String _branch({required bool first, required bool last}) => switch ((first, last)) {
  (true, true) => '└─ ',
  (true, false) => '├─ ',
  (false, true) => '   ',
  (false, false) => '│  ',
};
