/// An item of `den.ui.status`. The position is `left` or `right`.
typedef StatusItem = ({String id, String text, String position, Object? color});

/// The status items of the extensions.
class StatusItems {
  final _items = <String, StatusItem>{};

  /// Those with the position `left`, then those at the `right`.
  Iterable<StatusItem> get items =>
      _items.values.where((i) => i.position != 'right').followedBy(_items.values.where((i) => i.position == 'right'));

  /// Takes the items of a `session` message in place of the old ones.
  void start(Map<String, Object?> info) {
    final positions = (info['status_positions'] as Map?) ?? {};
    final colors = (info['status_colors'] as Map?) ?? {};
    _items.clear();
    for (final MapEntry(:key, :value) in ((info['status'] as Map?) ?? {}).entries) {
      _set('$key', '$value', positions[key], colors[key]);
    }
  }

  void receive(Map<String, Object?> m) {
    if (m['type'] != 'status') return;
    final (id, text) = ('${m['id']}', m['text'] as String?);
    text == null ? _items.remove(id) : _set(id, text, m['position'], m['color']);
  }

  /// Shows an item of the TUI itself, or removes it when [text] is null.
  void showOwn(String id, String? text, {String color = 'dim'}) =>
      text == null ? _items.remove('den/$id') : _set('den/$id', text, 'left', color);

  void _set(String id, String text, Object? position, Object? color) =>
      _items[id] = (id: id, text: text, position: '${position ?? 'left'}', color: color);
}

/// [path] with the directory [home] as `~`.
String tilde(String path, String? home) {
  if (home == null || home.isEmpty || !path.startsWith(home)) return path;
  final rest = path.substring(home.length);
  // `/home/me2` is not inside `/home/me`.
  return rest.isEmpty || rest.startsWith('/') || rest.startsWith(r'\') ? '~$rest' : path;
}
