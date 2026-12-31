import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// The guides that `tool/package.sh` puts into the package, by file name, with LF line ends also on Windows.
final guides = {
  for (final file in Directory('docs').listSync().whereType<File>())
    if (file.uri.pathSegments.last case final name when name.endsWith('.md') && name != 'BRAND.md')
      name: file.readAsStringSync().replaceAll('\r\n', '\n'),
};

/// The anchors of the headings in [markdown], as GitHub makes them.
Set<String> anchors(String markdown) => {
  for (final match in RegExp(r'^#+ (.+)$', multiLine: true).allMatches(markdown))
    match[1]!.toLowerCase().replaceAll(RegExp(r'[^\w\- ]'), '').replaceAll(' ', '-'),
};

/// The keys in [value] that [schema] does not have.
List<String> unknownKeys(Object? value, Map<String, Object?> schema) {
  if (value is List) {
    final items = schema['items'];
    return items is Map<String, Object?> ? [for (final item in value) ...unknownKeys(item, items)] : [];
  }
  if (value is! Map<String, Object?>) return [];
  final properties = schema['properties'] as Map<String, Object?>? ?? const {};
  final unknown = <String>[];
  value.forEach((key, item) {
    final property = properties[key] ?? schema['additionalProperties'];
    if (property is Map<String, Object?>) {
      unknown.addAll(unknownKeys(item, property));
    } else {
      unknown.add(key);
    }
  });
  return unknown;
}

void main() {
  test('each link of a guide goes to a file of the package, or is a full address', () {
    guides.forEach((name, text) {
      for (final match in RegExp(r'\]\(([^)\s]+)\)').allMatches(text)) {
        final link = match[1]!;
        if (link.startsWith('https://')) continue;
        final [path, ...anchor] = link.split('#');
        final reason = '$link in docs/$name';
        if (path.isEmpty || guides.containsKey(path)) {
          final target = path.isEmpty ? text : guides[path]!;
          if (anchor.isNotEmpty) expect(anchors(target), contains(anchor.single), reason: reason);
        } else {
          expect(path, matches(r'^(examples|\.\./schemas)/[\w.-]+$'), reason: reason);
          expect(File('docs/$path').existsSync(), isTrue, reason: reason);
        }
      }
    });
  });

  test('README.md leads to every guide', () {
    for (final name in guides.keys.where((name) => name != 'README.md')) {
      expect(guides['README.md'], contains('($name'), reason: name);
    }
  });

  test('the JSON examples have only fields that den knows', () {
    var seen = 0;
    guides.forEach((name, text) {
      if (name == 'extensions.md') return; // test/guide_test.dart runs its examples.
      for (final match in RegExp(r'```json\n(.*?)```', dotAll: true).allMatches(text)) {
        final json = jsonDecode(match[1]!) as Map<String, Object?>;
        final schema = File('schemas/${Uri.parse('${json[r'$schema']}').pathSegments.last}');
        final known = jsonDecode(schema.readAsStringSync()) as Map<String, Object?>;
        expect(unknownKeys(json, known), isEmpty, reason: 'docs/$name:\n${match[1]}');
        seen++;
      }
    });
    expect(seen, greaterThan(4));
  });

  test('settings.md names every color and built-in theme', () {
    final theme = jsonDecode(File('schemas/theme.schema.json').readAsStringSync()) as Map;
    final properties = theme['properties'] as Map;
    final names = [...properties.keys, ...(properties['base'] as Map)['enum'] as List];
    for (final name in names.where((name) => name != 'base' && name != r'$schema')) {
      expect(guides['settings.md'], contains('`$name`'));
    }
  });
}
