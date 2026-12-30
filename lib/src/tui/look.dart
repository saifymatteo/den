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

  /// The color of [field] in [section] as the extension gave it, for `Palette.colorOf`; null when unset.
  Object? color(String section, String field) => _sections[section]?[field];
}
