import '../lua/host.dart' show HostError;
import 'colors.dart';

/// The place of a widget and whether it shows, as `/widgets` saves it. [id] is `<extension>/<id>`.
typedef WidgetPlace = ({String id, bool visible});

/// Reads the places from JSON: a list of `{id, visible}` in order.
List<WidgetPlace> widgetPlaces(Object? json) => [
  for (final place in (json as List? ?? const []).cast<Map>())
    (id: place['id'] as String, visible: place['visible'] as bool),
];

List<Map<String, Object?>> widgetPlacesJson(List<WidgetPlace> places) => [
  for (final place in places) {'id': place.id, 'visible': place.visible},
];

/// Rows of one widget: a longer list needs a row that counts the rest.
const maxWidgetRows = 50;

/// A longer text is cut: no screen shows it.
const _maxText = 200;

/// Checks what an extension gave to `den.ui.widget` and returns it for the clients:
/// `{title, count, summary, color, replaces, rows: [{mark, label, cut, values: [{text, color}], color, bar, since}]}`.
/// Throws [HostError].
Map<String, Object?> checkWidget(Object? widget) {
  try {
    return _widget(widget);
  } on HostError catch (e) {
    throw HostError('den.ui.widget: ${e.message}');
  }
}

Map<String, Object?> _widget(Object? widget) {
  final fields = _table('the widget', widget, const {'title', 'count', 'summary', 'color', 'replaces', 'rows'});
  final title = _text('title', fields['title']);
  if (title == null) throw HostError('title is required');
  // Lua has one empty table for a list and an object.
  final rows = fields['rows'] is Map && (fields['rows'] as Map).isEmpty ? const [] : fields['rows'];
  if (rows is! List) throw HostError('rows must be a list');
  if (rows.length > maxWidgetRows) throw HostError('more than $maxWidgetRows rows');
  return {
    'title': title,
    'count': ?_text('count', fields['count']),
    'summary': ?_text('summary', fields['summary']),
    'color': ?_color(fields['color']),
    'replaces': ?_text('replaces', fields['replaces']),
    'rows': [for (final row in rows) checkRow(row)],
  };
}

const _rowFields = {'mark', 'label', 'cut', 'values', 'color', 'bar', 'since'};

/// Checks one row of a widget, or of another list that draws its rows like one and has the fields [more] too: those
/// are not in the result. Throws [HostError].
Map<String, Object?> checkRow(Object? row, {Set<String> more = const {}}) {
  final fields = _table('a row', row, {..._rowFields, ...more});
  final (cut, bar, since, values) = (fields['cut'], fields['bar'], fields['since'], fields['values'] ?? const []);
  if (cut != null && cut != 'start' && cut != 'end') throw HostError('cut must be start or end');
  if (bar != null && (bar is! num || bar < 0 || bar > 1)) throw HostError('bar must be 0 to 1');
  if (since is! num?) throw HostError('since must be a time of den.now()');
  if (values is! List && !(values is Map && values.isEmpty)) throw HostError('values must be a list');
  return {
    'mark': ?_text('mark', fields['mark']),
    'label': ?_text('label', fields['label']),
    'cut': ?cut,
    'color': ?_color(fields['color']),
    'bar': ?bar,
    'since': ?since?.toInt(),
    if (values is List && values.isNotEmpty) 'values': [for (final value in values) _value(value)],
  };
}

/// A value is a text, or `{text, color}`.
Map<String, Object?> _value(Object? value) {
  if (value is! Map) return {'text': _text('a value', value) ?? ''};
  final fields = _table('a value', value, const {'text', 'color'});
  return {'text': _text('text of a value', fields['text']) ?? '', 'color': ?_color(fields['color'])};
}

Map<Object?, Object?> _table(String name, Object? value, Set<String> known) {
  if (value is! Map) throw HostError('$name must be a table');
  for (final field in value.keys) {
    if (!known.contains(field)) throw HostError('$name has an unknown field $field');
  }
  return value;
}

/// One line without control characters: a file name must not reach the terminal as an escape sequence.
String? _text(String name, Object? value) {
  if (value == null) return null;
  if (value is! String && value is! num) throw HostError('$name must be a text');
  final text = '$value'.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]'), ' ');
  return text.runes.length > _maxText ? '${String.fromCharCodes(text.runes.take(_maxText - 1))}…' : text;
}

String? _color(Object? value) {
  if (value == null) return null;
  if (isColor(value)) return value as String;
  throw HostError('color $colorRule');
}
