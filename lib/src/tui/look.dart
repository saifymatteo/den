import 'package:nocterm/nocterm.dart';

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
