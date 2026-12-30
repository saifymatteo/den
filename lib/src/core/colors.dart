/// The colors that an extension can name. The theme of the client gives each its value.
const colorNames = {'accent', 'good', 'warning', 'bad', 'info', 'dim'};

final hexColor = RegExp(r'^#[0-9a-fA-F]{6}$');

/// Whether [value] is a color that an extension can give: `#rrggbb`, or one of [colorNames].
bool isColor(Object? value) => value is String && (colorNames.contains(value) || hexColor.hasMatch(value));

/// What [isColor] accepts, for an error.
final colorRule = 'must be a #rrggbb color or one of ${colorNames.join(', ')}';
