import 'package:nocterm/nocterm.dart';

/// den's own colors: a warm accent, one color for what extensions say, and the greys of the terminal.
abstract final class Palette {
  static const accent = Color(0xe0a458);
  static const extension = Color(0x9a8fd0);
  static const good = Color(0x8fb573);
  static const bad = Color(0xe06c5a);
  static const link = Color(0x7fa8b8);
  static const code = Color(0xc8b78a);

  /// The band behind a prompt of the user, and its text.
  static const band = Color(0x3a2f22);
  static const bandText = Color(0xf0e6d8);

  /// The bands behind a message of an extension and behind tool calls.
  static const extensionBand = Color(0x2b2838);
  static const toolBand = Color(0x25272c);
}

/// A `#rrggbb` color, or null.
Color? hexColor(Object? hex) => hex is String ? Color(int.parse(hex.substring(1), radix: 16)) : null;

/// The look sections that extensions set with `den.ui.style`. A new `style`
/// message makes a new object, so a view can keep what it drew for one.
class Look {
  Look(Object? style)
    : _sections = {
        for (final MapEntry(:key, :value) in ((style as Map?) ?? const {}).entries)
          '$key': (value as Map).cast<String, Object?>(),
      };

  final Map<String, Map<String, Object?>> _sections;

  /// The fields of a section, or null when no extension set it.
  Map<String, Object?>? operator [](String section) => _sections[section];

  /// The color of [field] in [section], or null when unset.
  Color? color(String section, String field) => hexColor(_sections[section]?[field]);
}
