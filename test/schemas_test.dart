import 'dart:convert';
import 'dart:io';

import 'package:den/src/core/settings.dart';
import 'package:den/src/tui/keymap.dart';
import 'package:den/src/tui/theme.dart';
import 'package:test/test.dart';

import '../tool/schemas.dart' show generateSchemas;
import 'support/harness.dart';

void main() {
  test('the schemas are up to date (else run: dart run tool/schemas.dart)', () {
    generateSchemas().forEach((name, text) {
      expect(File('schemas/$name.schema.json').readAsStringSync().replaceAll('\r\n', '\n'), text, reason: name);
    });
  });

  group(r'a file with $schema', () {
    late Harness h;
    setUp(() => h = Harness.create());

    File write(String name, Map<String, Object?> json) => File('${h.dataDir}/$name')
      ..createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({r'$schema': 'x', ...json}));
    Object? schemaOf(String name) => (jsonDecode(File('${h.dataDir}/$name').readAsStringSync()) as Map)[r'$schema'];
    final token = Option.fromJson('token', {'type': 'secret'});

    test('is read, and keeps it when den writes', () async {
      write('settings.json', {
        'disabled': ['web'],
      });
      write('auth.json', {
        'mine': {'token': 'abc'},
      });
      write('mcp.json', {'mcpServers': <String, Object?>{}});
      write('themes/own.json', {'accent': '#010203'});
      write('keybindings.json', {'app.exit': 'f2'});

      expect(Settings.read(h.dataDir).secrets, {'mine.token': 'abc'});
      Settings.change(h.dataDir, (settings) => settings.setOption('mine', token, 'def'));
      expect(Settings.read(h.dataDir).secrets, {'mine.token': 'def'});
      final keymap = Keymap.open(h.dataDir)..set('app.session.new', 'alt+n');
      expect([...keymap.problems, ...keymap.unknown], isEmpty);
      final themes = Themes.open(h.dataDir);
      expect(themes.problems, isEmpty);
      expect(themes.isOwn('own'), isTrue);
      for (final name in ['settings.json', 'auth.json', 'keybindings.json']) {
        expect(schemaOf(name), 'x', reason: name);
      }
      expect((await h.core()).log.warnings, isEmpty);
    });

    test('is what den makes, for settings and keys', () {
      Settings.change(h.dataDir, (settings) => settings.disabled.add('web'));
      Keymap.open(h.dataDir).set('app.session.new', 'alt+n');
      expect(schemaOf('settings.json'), schemaUrl('settings'));
      expect(schemaOf('keybindings.json'), schemaUrl('keybindings'));
    });
  });
}
