import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:nocterm/nocterm.dart';

import '../core/colors.dart';

/// The colors of a theme. The text of replies has no color here: it keeps that of the terminal, and so does
/// the background of the screen. Text on a band has one, because the theme colors the band.
class Palette {
  const Palette({
    required this.accent,
    required this.extension,
    required this.good,
    required this.warning,
    required this.bad,
    required this.info,
    required this.link,
    required this.code,
    required this.dim,
    required this.line,
    required this.promptBackground,
    required this.bandText,
    required this.extensionBackground,
    required this.toolBackground,
  });

  /// [base] with the [colors] of a theme file in place of its own.
  Palette.over(Palette base, Map<String, Color> colors)
    : this(
        accent: colors['accent'] ?? base.accent,
        extension: colors['extension'] ?? base.extension,
        good: colors['good'] ?? base.good,
        warning: colors['warning'] ?? base.warning,
        bad: colors['bad'] ?? base.bad,
        info: colors['info'] ?? base.info,
        link: colors['link'] ?? base.link,
        code: colors['code'] ?? base.code,
        dim: colors['dim'] ?? base.dim,
        line: colors['line'] ?? base.line,
        promptBackground: colors['prompt_background'] ?? base.promptBackground,
        bandText: colors['band_text'] ?? base.bandText,
        extensionBackground: colors['extension_background'] ?? base.extensionBackground,
        toolBackground: colors['tool_background'] ?? base.toolBackground,
      );

  /// The names of the colors in a theme file.
  static const names = {
    'accent', 'extension', 'good', 'warning', 'bad', 'info', 'link', 'code', 'dim', 'line', //
    'prompt_background', 'band_text', 'extension_background', 'tool_background',
  };

  /// Headings, bullets, marked rows and the bar of a prompt.
  final Color accent;

  /// The bar and the title of a message of an extension.
  final Color extension;
  final Color good, warning, bad, info;
  final Color link;

  /// Inline code and the arguments of tool calls.
  final Color code;

  /// Text that matters less.
  final Color dim;

  /// Borders and rules.
  final Color line;
  final Color promptBackground, extensionBackground, toolBackground;

  /// Text on these three backgrounds.
  final Color bandText;

  /// A text on [accent].
  Color get onAccent =>
      0.299 * accent.red + 0.587 * accent.green + 0.114 * accent.blue > 128 ? const Color(0x1d1f21) : Colors.white;

  /// This palette for text on the band [background]: a color that is hard to read there gets lighter on a
  /// dark band and darker on a light one.
  Palette on(Color background) {
    const black = Color(0x000000), white = Color(0xffffff);
    final end = contrast(black, background) > contrast(white, background) ? black : white;
    Color readable(Color color) {
      for (var part = 0.0; part < 1; part += 0.05) {
        final mixed = Color.lerp(color, end, part)!;
        if (contrast(mixed, background) >= 4.5) return mixed;
      }
      return end;
    }

    return Palette.over(this, {
      'accent': readable(accent),
      'extension': readable(extension),
      'good': readable(good),
      'warning': readable(warning),
      'bad': readable(bad),
      'info': readable(info),
      'link': readable(link),
      'code': readable(code),
      'dim': readable(dim),
    });
  }

  /// The contrast of two colors as WCAG 2 defines it: from 1 to 21. Text needs 4.5.
  static double contrast(Color a, Color b) {
    double linear(int part) {
      final value = part / 255;
      return value <= 0.04045 ? value / 12.92 : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
    }

    double light(Color c) => 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue);
    final (x, y) = (light(a), light(b));
    return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
  }

  /// The color that an extension gave: `#rrggbb`, or one of [colorNames]. Null when it gave none.
  Color? colorOf(Object? given) => switch (given) {
    'accent' => accent,
    'good' => good,
    'warning' => warning,
    'bad' => bad,
    'info' => info,
    'dim' => dim,
    final String hex when hexColor.hasMatch(hex) => Color(int.parse(hex.substring(1), radix: 16)),
    _ => null,
  };

  /// The palette of the closest [PaletteScope]; outside of one, that of the theme `den`.
  static Palette of(BuildContext context) =>
      context.dependOnInheritedComponentOfExactType<PaletteScope>()?.palette ?? builtInThemes[defaultTheme]!;
}

/// Gives [palette] to the components below. A change draws all of them again that use it.
class PaletteScope extends InheritedComponent {
  const PaletteScope({super.key, required this.palette, required super.child});

  final Palette palette;

  @override
  bool updateShouldNotify(PaletteScope oldComponent) => !identical(palette, oldComponent.palette);
}

/// The themes to choose from: [builtInThemes], and the files `<data dir>/themes/<name>.json` of the user. A file
/// names only the colors that differ from its `base`, a built-in theme (`den` when it names none):
/// `{"base": "dracula", "accent": "#ff79c6"}`.
class Themes {
  Themes.open(String dataDir) : _dir = Directory('$dataDir${Platform.pathSeparator}themes') {
    load();
  }

  Themes.builtIn() : _dir = null;

  final Directory? _dir;
  final _own = <String, Palette>{};

  /// What is wrong with the files of the last [load]. Such a file gives no theme.
  final problems = <String>[];

  /// All names: the themes of the user, then the built-in ones.
  List<String> get names => [
    ..._own.keys,
    for (final name in builtInThemes.keys)
      if (!_own.containsKey(name)) name,
  ];

  /// The theme [name], or null when there is none. A file of the user wins over a built-in theme.
  Palette? operator [](String name) => _own[name] ?? builtInThemes[name];

  /// Whether the theme [name] is from a file of the user.
  bool isOwn(String name) => _own.containsKey(name);

  /// What tells the theme [name] from the others, for lists; null for most of them.
  String? about(String name) => isOwn(name)
      ? 'from your themes'
      : lightThemes.contains(name)
      ? 'for a light terminal'
      : null;

  /// Reads the files again.
  void load() {
    _own.clear();
    problems.clear();
    final dir = _dir;
    if (dir == null || !dir.existsSync()) return;
    final List<File> files;
    try {
      files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException catch (e) {
      problems.add('themes: ${e.message}');
      return;
    }
    for (final file in files) {
      final fileName = file.uri.pathSegments.last;
      try {
        _own[fileName.substring(0, fileName.length - '.json'.length)] = _read(file);
      } on FormatException catch (e) {
        problems.add('themes/$fileName: ${e.message}');
      } on FileSystemException catch (e) {
        problems.add('themes/$fileName: ${e.message}');
      }
    }
  }

  static Palette _read(File file) {
    final json = jsonDecode(file.readAsStringSync());
    if (json is! Map<String, Object?>) throw const FormatException('expected an object');
    json.remove(r'$schema');
    final baseName = json.remove('base') ?? defaultTheme;
    final base = builtInThemes[baseName];
    if (base == null) throw FormatException('base must be one of ${builtInThemes.keys.join(', ')}');
    return Palette.over(base, {
      for (final MapEntry(:key, :value) in json.entries)
        if (!Palette.names.contains(key))
          key: throw FormatException('no color is named $key')
        else if (value is String && hexColor.hasMatch(value))
          key: base.colorOf(value)!
        else
          key: throw FormatException('$key must be a #rrggbb color'),
    });
  }
}

const defaultTheme = 'den';

/// The built-in themes for a terminal with a light background.
const lightThemes = {'catppuccin-latte'};

const builtInThemes = {
  defaultTheme: Palette(
    accent: Color(0xe0a458),
    extension: Color(0x9a8fd0),
    good: Color(0x8fb573),
    warning: Color(0xe8b04b),
    bad: Color(0xe06c5a),
    info: Color(0x7fa8d8),
    link: Color(0x7fa8b8),
    code: Color(0xc8b78a),
    dim: Color(0x9299a6),
    line: Color(0x5f6673),
    promptBackground: Color(0x3a2f22),
    bandText: Color(0xf0e6d8),
    extensionBackground: Color(0x2b2838),
    toolBackground: Color(0x25272c),
  ),
  'catppuccin-latte': Palette(
    accent: Color(0x8839ef),
    extension: Color(0x179299),
    good: Color(0x40a02b),
    warning: Color(0xdf8e1d),
    bad: Color(0xd20f39),
    info: Color(0x1e66f5),
    link: Color(0x1e66f5),
    code: Color(0xbf4b08),
    dim: Color(0x6c6f85),
    line: Color(0xacb0be),
    promptBackground: Color(0xddd3f0),
    bandText: Color(0x4c4f69),
    extensionBackground: Color(0xd3e6e7),
    toolBackground: Color(0xe0e3ea),
  ),
  'catppuccin-mocha': Palette(
    accent: Color(0xcba6f7),
    extension: Color(0x94e2d5),
    good: Color(0xa6e3a1),
    warning: Color(0xf9e2af),
    bad: Color(0xf38ba8),
    info: Color(0x89b4fa),
    link: Color(0x89b4fa),
    code: Color(0xfab387),
    dim: Color(0x9399b2),
    line: Color(0x585b70),
    promptBackground: Color(0x45395c),
    bandText: Color(0xcdd6f4),
    extensionBackground: Color(0x263b42),
    toolBackground: Color(0x313244),
  ),
  'dracula': Palette(
    accent: Color(0xbd93f9),
    extension: Color(0xff79c6),
    good: Color(0x50fa7b),
    warning: Color(0xffb86c),
    bad: Color(0xff5555),
    info: Color(0x8be9fd),
    link: Color(0x8be9fd),
    code: Color(0xf1fa8c),
    dim: Color(0x8b95c0),
    line: Color(0x6272a4),
    promptBackground: Color(0x483d66),
    bandText: Color(0xf8f8f2),
    extensionBackground: Color(0x4a2f47),
    toolBackground: Color(0x363949),
  ),
  'gruvbox-dark': Palette(
    accent: Color(0xfe8019),
    extension: Color(0xd3869b),
    good: Color(0xb8bb26),
    warning: Color(0xfabd2f),
    bad: Color(0xfb4934),
    info: Color(0x83a598),
    link: Color(0x83a598),
    code: Color(0x8ec07c),
    dim: Color(0xa89984),
    line: Color(0x665c54),
    promptBackground: Color(0x553a22),
    bandText: Color(0xfbf1c7),
    extensionBackground: Color(0x47333b),
    toolBackground: Color(0x3c3836),
  ),
  'nord': Palette(
    accent: Color(0x88c0d0),
    extension: Color(0xb48ead),
    good: Color(0xa3be8c),
    warning: Color(0xebcb8b),
    bad: Color(0xd0727c),
    info: Color(0x81a1c1),
    link: Color(0x8fbcbb),
    code: Color(0xd08770),
    dim: Color(0x929db3),
    line: Color(0x5b6780),
    promptBackground: Color(0x3f566b),
    bandText: Color(0xeceff4),
    extensionBackground: Color(0x483f54),
    toolBackground: Color(0x3b4252),
  ),
  'tokyo-night': Palette(
    accent: Color(0x7aa2f7),
    extension: Color(0xbb9af7),
    good: Color(0x9ece6a),
    warning: Color(0xe0af68),
    bad: Color(0xf7768e),
    info: Color(0x7dcfff),
    link: Color(0x7dcfff),
    code: Color(0xff9e64),
    dim: Color(0x787fa5),
    line: Color(0x474f74),
    promptBackground: Color(0x2c3d68),
    bandText: Color(0xc0caf5),
    extensionBackground: Color(0x372f52),
    toolBackground: Color(0x272a3f),
  ),
};
