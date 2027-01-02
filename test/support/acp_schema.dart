import 'dart:convert';
import 'dart:io';

/// The published schema of ACP, version 1. See THIRD_PARTY.md.
final _types =
    (jsonDecode(File('test/support/acp/schema.json').readAsStringSync()) as Map)[r'$defs'] as Map<String, Object?>;

/// What is wrong with the [value] that an agent sends for [method], or null: the params of a notification, or with
/// [isResult] the result of a request. A kind that the schema does not name is a problem, although ACP allows it.
String? acpProblem(String method, Object? value, {bool isResult = false}) {
  final type = _types.entries.where((e) {
    final schema = e.value! as Map;
    return schema['x-method'] == method && e.key.endsWith(isResult ? 'Response' : 'Notification');
  }).firstOrNull;
  return type == null ? 'the schema has no $method' : _problem(type.key, type.value, value);
}

String? _problem(String at, Object? schema, Object? value) {
  if (schema is! Map) return null;
  String? all(Iterable<Object?> parts) =>
      parts.map((part) => _problem(at, part, value)).where((problem) => problem != null).firstOrNull;

  if (schema[r'$ref'] case final String ref) {
    if (_problem(at, _types[ref.split('/').last], value) case final problem?) return problem;
  }
  if (schema['type'] case final type?) {
    final allowed = type is List ? type : [type];
    if (!allowed.any((name) => _isA(name as String, value))) return '$at must be ${allowed.join(' or ')}';
  }
  if (schema.containsKey('const') && schema['const'] != value) return '$at must be ${schema['const']}';
  if (schema['enum'] case final List<Object?> values when !values.contains(value)) return '$at must be one of $values';
  if (all(schema['allOf'] as List? ?? const []) case final problem?) return problem;
  for (final key in const ['anyOf', 'oneOf']) {
    final branches = (schema[key] as List?)?.where((branch) => (branch as Map)['title'] != 'other');
    if (branches == null) continue;
    final problems = [for (final branch in branches) _problem(at, branch, value)];
    if (!problems.contains(null)) return '$at fits none of: ${problems.join('; ')}';
  }
  if (value is Map) {
    for (final name in schema['required'] as List? ?? const []) {
      if (!value.containsKey(name)) return '$at.$name is missing';
    }
    for (final MapEntry(:key, value: part) in (schema['properties'] as Map? ?? const {}).entries) {
      if (!value.containsKey(key)) continue;
      if (_problem('$at.$key', part, value[key]) case final problem?) return problem;
    }
  }
  if (value is List) {
    for (final (i, item) in value.indexed) {
      if (_problem('$at[$i]', schema['items'], item) case final problem?) return problem;
    }
  }
  return null;
}

bool _isA(String type, Object? value) => switch (type) {
  'null' => value == null,
  'string' => value is String,
  'boolean' => value is bool,
  'integer' => value is int,
  'number' => value is num,
  'array' => value is List,
  'object' => value is Map,
  _ => throw StateError('the schema has the unknown type $type'),
};
