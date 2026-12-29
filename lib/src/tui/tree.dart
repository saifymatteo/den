/// An entry that `/tree` shows, from the `tree` message.
typedef TreeNode = ({String id, String? parent, String kind, String text});

/// What `/tree` shows; Ctrl+O goes to the next one.
enum TreeFilter {
  noTools('without tools'),
  prompts('prompts only'),
  all('all');

  const TreeFilter(this.label);
  final String label;

  bool shows(String kind) => switch (this) {
    noTools => kind != 'tool',
    prompts => kind == 'prompt',
    all => true,
  };
}

/// The nodes that [filter] shows, as rows from top to bottom. A row has lines
/// in front only where the tree branches, so one long branch stays at the left.
/// The active branch, which ends at [leaf], comes first and has a `•`. [here]
/// is the row where the session is.
({List<(TreeNode, String prefix)> rows, String? here}) treeRows(List<TreeNode> nodes, String? leaf, TreeFilter filter) {
  final byId = {for (final n in nodes) n.id: n};
  TreeNode? visible(String? id) {
    var node = byId[id];
    while (node != null && !filter.shows(node.kind)) {
      node = byId[node.parent];
    }
    return node;
  }

  final active = <String>{};
  for (var node = byId[leaf]; node != null; node = byId[node.parent]) {
    active.add(node.id);
  }
  final children = <String?, List<TreeNode>>{};
  for (final node in nodes.where((n) => filter.shows(n.kind))) {
    children.putIfAbsent(visible(node.parent)?.id, () => []).add(node);
  }

  final rows = <(TreeNode, String)>[];
  void walk(String? parent, String indent) {
    var id = parent;
    while (true) {
      final next = [...?children[id]]
        ..sort((a, b) => (active.contains(a.id) ? 0 : 1) - (active.contains(b.id) ? 0 : 1));
      if (next.isEmpty) return;
      if (next.length == 1) {
        rows.add((next.single, '$indent${active.contains(next.single.id) ? '• ' : '  '}'));
        id = next.single.id;
        continue;
      }
      for (final (i, node) in next.indexed) {
        final last = i == next.length - 1;
        rows.add((node, '$indent${last ? '└─' : '├─'}${active.contains(node.id) ? '• ' : '  '}'));
        walk(node.id, '$indent${last ? '  ' : '│ '}');
      }
      return;
    }
  }

  walk(null, '');
  return (rows: rows, here: visible(leaf)?.id);
}
