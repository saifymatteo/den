import '../lua/host.dart';
import 'extensions.dart' show Extension;
import 'widgets.dart';

/// What the extensions show through `den.ui`: the status items, the look and the widgets.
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
    _style.clear();
    _send({'type': 'style', 'style': <String, Object?>{}});
  }

  /// Serves the host function [op], such as `ui.status`, for the [Extension] of the name [extension].
  /// [replaced]: `/reload` replaced it, so it can add no widget any more.
  void serve(String extension, String op, Map<String, Object?> args, {required bool replaced}) {
    switch (op) {
      case 'ui.status':
        final (id, text) = (args['id'], args['text']);
        if (id is! String) throw HostError('den.ui.status: id must be a string');
        if (text is! String?) throw HostError('den.ui.status: text must be a string or nil');
        final position = args['position'] ?? 'left';
        if (position is! String || !_statusPositions.contains(position)) {
          throw HostError('den.ui.status: position must be left, right or bar');
        }
        final color = args['color'];
        if (color != null && !_isColor(color)) throw HostError('den.ui.status: color must be a #rrggbb color');
        _setStatus(id, text, position: position, color: color as String?);
      case 'ui.widget':
        final (id, widget) = (args['id'], args['widget']);
        if (id is! String || id.isEmpty) throw HostError('den.ui.widget: id must be a string');
        final checked = widget == null ? null : checkWidget(widget);
        if (!replaced) _setWidget('$extension/$id', checked);
      case 'ui.insert':
        final text = args['text'];
        if (text is! String) throw HostError('den.ui.insert: text must be a string');
        _send({'type': 'insert', 'text': text});
      case 'ui.style':
        _style.addAll(_checkStyle(args['style']));
        _send({'type': 'style', 'style': Map.of(_style)});
      default:
        throw HostError('unknown host function $op');
    }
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

/// Places of a status item: the left or right of the footer, or the bar above the input.
const _statusPositions = {'left', 'right', 'bar'};

/// The fields of each `den.ui.style` section and the kind of value each takes:
/// `color` (`#rrggbb`), `border` (one of [_borderStyles]), `text` or `bool`.
const _styleFields = {
  'prompt': {'background': 'color', 'color': 'color'},
  'code': {'border': 'border', 'color': 'color', 'label': 'bool'},
  'bar': {'background': 'color', 'color': 'color'},
  'reply': {'time': 'bool', 'color': 'color'},
  'tool': {'border': 'border', 'color': 'color'},
  'footer': {'model': 'bool', 'separator': 'text'},
};

/// Border styles of a code block frame.
const _borderStyles = {'solid', 'rounded', 'double', 'bold', 'dashed', 'dotted'};

bool _isColor(Object? value) => value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value);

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
    'color' => _isColor(value),
    'border' => _borderStyles.contains(value),
    'text' => value is String,
    _ => value is bool,
  };
  if (ok) return value;
  throw HostError(switch (kind) {
    'color' => 'den.ui.style: $name must be a #rrggbb color',
    'border' => 'den.ui.style: $name must be one of ${_borderStyles.join(', ')}',
    'text' => 'den.ui.style: $name must be a string',
    _ => 'den.ui.style: $name must be a boolean',
  });
}
