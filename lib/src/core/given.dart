/// Checks of the values that an extension gave, as they come out of JSON. Each throws [HostError].
library;

import '../lua/host.dart' show HostError, LuaExtension;
import 'control_characters.dart';
import 'extensions.dart' show Handler;

/// The function behind [value]: the prelude sends `{function = <id>}` for one.
Handler? functionOf(LuaExtension ext, Object? value) => switch (value) {
  {'function': final int id} => Handler(ext, id),
  _ => null,
};

Map<Object?, Object?> fieldsOf(String what, Object? value, Set<String> known) {
  if (value is! Map) throw HostError('$what must be a table with names');
  for (final field in value.keys) {
    if (known.contains(field)) continue;
    final verb = what.endsWith('options') ? 'have' : 'has';
    throw HostError('$what $verb an unknown field "$field"; known: ${known.join(', ')}');
  }
  return value;
}

/// [value] as a list, or null when it is none. Lua has one empty table for a list and an object.
List<Object?>? asList(Object? value) => switch (value) {
  final List<Object?> list => list,
  Map(isEmpty: true) => const [],
  _ => null,
};

List<Object?> listOf(String what, Object? value) => asList(value) ?? (throw HostError('$what must be a list'));

String lineOf(String what, String field, Map<Object?, Object?> fields) {
  final article = field == 'name' ? 'a name' : 'a $field';
  return switch (fields[field]) {
    final String text when isPlain(text) => text,
    _ => throw HostError('$what needs $article: a text of one line'),
  };
}

bool flagOf(String field, Map<Object?, Object?> fields) => switch (fields[field]) {
  null => false,
  final bool flag => flag,
  _ => throw HostError('$field must be true or false'),
};

/// Whether the user can type [text] as it is, and a terminal can show it.
bool isPlain(String text) => text.isNotEmpty && text.trim() == text && !text.contains(controlCharacters);
