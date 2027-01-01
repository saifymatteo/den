import '../lua/host.dart';
import 'colors.dart';
import 'extensions.dart' show Extension;
import 'widgets.dart';

/// What the extensions show through `den.ui`: the status items, the look, the widgets and what they loaded.
/// It checks each call, keeps the state for new clients ([info]) and sends each change.
class ExtensionUi {
  ExtensionUi(this._send);

  /// Sends a message to the clients.
  final void Function(Map<String, Object?> message) _send;

  /// Status items by id: text, position and color.
  final _status = <String, ({String text, String position, String? color})>{};

  /// The widgets by `<extension>/<id>`, as [checkWidget] gives them.
  final _widgets = <String, Map<String, Object?>>{};

  /// The look sections; a later call replaces a section.
  final _style = <String, Map<String, Object?>>{};

  /// What the extensions loaded: items by kind, then by extension.
  final _loaded = <String, Map<String, List<Map<String, Object?>>>>{};

  /// What the extensions loaded, as `{kind, items: [{name, from}]}`; a kind that several extensions share is one item.
  List<Map<String, Object?>> get loaded => [
    for (final MapEntry(key: kind, value: byExtension) in _loaded.entries)
      if (byExtension.values.expand((items) => items).toList() case final items when items.isNotEmpty)
        {'kind': kind, 'items': items},
  ];

  /// The state, for the `session` message.
  Map<String, Object?> get info => {
    'status': {for (final MapEntry(:key, :value) in _status.entries) key: value.text},
    'status_positions': {for (final MapEntry(:key, :value) in _status.entries) key: value.position},
    'status_colors': {for (final MapEntry(:key, :value) in _status.entries) key: ?value.color},
    'style': Map.of(_style),
    'widgets': Map.of(_widgets),
  };

  /// Removes everything, also from the clients.
  void clear() {
    for (final id in _status.keys.toList()) {
      _setStatus(id, null);
    }
    for (final id in _widgets.keys.toList()) {
      _setWidget(id, null);
    }
    _loaded.clear();
    _style.clear();
    _send({'type': 'style', 'style': <String, Object?>{}});
  }

  /// Serves `den.ui.status`.
  void status(Map<String, Object?> args) {
    final (id, text) = (args['id'], args['text']);
    if (id is! String) throw HostError('den.ui.status: id must be a string');
    if (text is! String?) throw HostError('den.ui.status: text must be a string or nil');
    final position = args['position'] ?? 'left';
    if (position is! String || !_statusPositions.contains(position)) {
      throw HostError('den.ui.status: position must be left or right');
    }
    final color = args['color'];
    if (color != null && !isColor(color)) throw HostError('den.ui.status: color $colorRule');
    _setStatus(id, text, position: position, color: color as String?);
  }

  /// Serves `den.ui.widget` for the [Extension] of the name [extension].
  /// [replaced]: `/reload` replaced it, so it can add no widget any more.
  void widget(String extension, Map<String, Object?> args, {required bool replaced}) {
    final (id, widget) = (args['id'], args['widget']);
    if (id is! String || id.isEmpty) throw HostError('den.ui.widget: id must be a string');
    final checked = widget == null ? null : checkWidget(widget);
    if (!replaced) _setWidget('$extension/$id', checked);
  }

  /// Serves `den.ui.loaded` for the [Extension] of the name [extension]. It sends nothing: clients show this only
  /// at the start of a session and after `/reload`. [replaced] is as in [widget].
  void setLoaded(String extension, Map<String, Object?> args, {required bool replaced}) {
    final (kind, given) = (args['kind'], args['names']);
    if (kind is! String || kind.isEmpty) throw HostError('den.ui.loaded: kind must be a string');
    if (kind == 'extensions') throw HostError('den.ui.loaded: den itself tells the extensions; use another kind');
    // Lua has one empty table for a list and an object.
    final names = given == null || given is Map && given.isEmpty ? const <Object?>[] : given;
    if (names is! List) throw HostError('den.ui.loaded: names must be a list');
    final items = names.map(_loadedItem).toList();
    if (!replaced) _loaded.putIfAbsent(oneLine(kind), () => {})[extension] = items;
  }

  /// Serves `den.ui.insert`.
  void insert(Map<String, Object?> args) {
    final text = args['text'];
    if (text is! String) throw HostError('den.ui.insert: text must be a string');
    _send({'type': 'insert', 'text': text});
  }

  /// Serves `den.ui.style`.
  void style(Map<String, Object?> args) {
    _style.addAll(_checkStyle(args['style']));
    _send({'type': 'style', 'style': Map.of(_style)});
  }

  /// Sets the status item [id], or removes it when [text] is null.
  void _setStatus(String id, String? text, {String position = 'left', String? color}) {
    text == null ? _status.remove(id) : _status[id] = (text: text, position: position, color: color);
    _send({'type': 'status', 'id': id, 'text': text, if (text != null) 'position': position, 'color': ?color});
  }

  /// Shows [widget] under [id], or removes it when null.
  void _setWidget(String id, Map<String, Object?>? widget) {
    widget == null ? _widgets.remove(id) : _widgets[id] = widget;
    _send({'type': 'widget', 'id': id, 'widget': widget});
  }
}

/// A name that `den.ui.loaded` got: a string, or `{name, from}`.
Map<String, Object?> _loadedItem(Object? item) => switch (item) {
  final String name => {'name': oneLine(name)},
  {'name': final String name, 'from': final String from} => {'name': oneLine(name), 'from': oneLine(from)},
  {'name': final String name} when !item.containsKey('from') => {'name': oneLine(name)},
  _ => throw HostError('den.ui.loaded: a name must be a string or {name, from}'),
};

/// [text] for one line of a client: a file name must not reach the terminal as an escape sequence.
String oneLine(String text) => text.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ');

/// Places of a status item: the left or right end of the last line.
const _statusPositions = {'left', 'right'};

/// The fields of each `den.ui.style` section and the kind of value each takes:
/// `color` ([isColor]) or `bool`.
const _styleFields = {
  'prompt': {'background': 'color', 'color': 'color'},
  'code': {'color': 'color'},
  'reply': {'time': 'bool', 'color': 'color'},
  'tool': {'background': 'color', 'color': 'color'},
};

/// Checks a `den.ui.style` table against [_styleFields]; throws [HostError].
Map<String, Map<String, Object?>> _checkStyle(Object? style) {
  if (style is! Map) throw HostError('den.ui.style: expected a table');
  return {
    for (final MapEntry(key: section, value: fields) in style.entries)
      '$section': {
        for (final MapEntry(key: field, value: value) in _section(section, fields).entries)
          '$field': _checkField('$section.$field', _styleFields[section]![field], value),
      },
  };
}

Map<Object?, Object?> _section(Object? section, Object? fields) {
  if (!_styleFields.containsKey(section)) throw HostError('den.ui.style: unknown section $section');
  if (fields is! Map) throw HostError('den.ui.style: $section must be a table');
  return fields;
}

Object? _checkField(String name, String? kind, Object? value) {
  final ok = switch (kind) {
    null => throw HostError('den.ui.style: unknown field $name'),
    'color' => isColor(value),
    _ => value is bool,
  };
  if (ok) return value;
  throw HostError('den.ui.style: $name ${kind == 'color' ? colorRule : 'must be a boolean'}');
}
