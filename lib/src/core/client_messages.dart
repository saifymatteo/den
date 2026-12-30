/// Checks the messages that a client sends. Pure functions.
library;

/// Says what is wrong with the [value] of the field [name], or returns null.
typedef _Check = String? Function(String name, Object? value);

/// The fields of each client message. A type without fields is not here.
final _fields = <String, Map<String, _Check>>{
  'prompt': {'text': _string},
  'command': {'name': _string, 'args': _optional(_string)},
  'key': {'key': _string},
  'level': {'level': _string},
  'model': {'provider': _string, 'model': _optional(_string)},
  'tree': {'go': _optional(_string), 'summarize': _optional(_bool)},
  'extensions': {'set': _optional(_boolByName)},
  'settings': {
    'set': _optional(_listOf({'extension': _string, 'key': _string, 'value': _present})),
  },
  'widgets': {
    'set': _listOf({'id': _string, 'visible': _bool}),
  },
};

/// What is wrong with the fields of [message], or null. It names the first wrong field, and never
/// its value, which can be a secret. The core reports an unknown type itself.
String? clientMessageProblem(Map<String, Object?> message) {
  final type = message['type'];
  if (type is! String) return 'client message: type must be a string';
  final problem = _firstProblem('', message, _fields[type] ?? const {});
  return problem == null ? null : 'client message $type: $problem';
}

/// The first problem of [fields] in [value]. [prefix] stands before each field name, such as `set[0].`.
String? _firstProblem(String prefix, Map<Object?, Object?> value, Map<String, _Check> fields) {
  for (final MapEntry(key: name, value: check) in fields.entries) {
    final problem = check('$prefix$name', value[name]);
    if (problem != null) return problem;
  }
  return null;
}

String? _string(String name, Object? value) => value is String ? null : '$name must be a string';

String? _bool(String name, Object? value) => value is bool ? null : '$name must be true or false';

/// The option decides later which values it accepts; none accepts null.
String? _present(String name, Object? value) => value != null ? null : '$name must have a value';

_Check _optional(_Check check) =>
    (name, value) => value == null ? null : check(name, value);

/// An object such as `{"web": true}`.
String? _boolByName(String name, Object? value) {
  if (value is! Map<Object?, Object?>) return '$name must be an object';
  for (final MapEntry(:key, value: on) in value.entries) {
    if (key is! String) return '$name must have strings as names';
    final problem = _bool('$name.$key', on);
    if (problem != null) return problem;
  }
  return null;
}

/// A list of objects that each have [fields].
_Check _listOf(Map<String, _Check> fields) => (name, value) {
  if (value is! List<Object?>) return '$name must be a list';
  for (final (i, item) in value.indexed) {
    if (item is! Map<Object?, Object?>) return '$name[$i] must be an object';
    final problem = _firstProblem('$name[$i].', item, fields);
    if (problem != null) return problem;
  }
  return null;
};
