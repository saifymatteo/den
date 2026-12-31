import 'package:nocterm/nocterm.dart';

/// The color of a link. The terminal opens [target] at a click on the text, also where a line wraps (OSC 8).
///
/// Nocterm 0.9.0 has no links, and it copies each style field by field. The color is the only field that it
/// takes over as the same object, so the target travels in it. [closeLinks] ends the link.
class LinkColor extends Color {
  LinkColor(Color color, this.target) : super.fromRGB(color.red, color.green, color.blue);

  final String target;

  /// The same id on all parts of a link, so the terminal marks them as one.
  late final _start = '\x1b]8;id=${target.hashCode.toRadixString(16)};$target\x1b\\';

  @override
  String toAnsi({bool background = false}) => '${super.toAnsi(background: background)}${background ? '' : _start}';

  @override
  bool operator ==(Object other) => super == other && other is LinkColor && other.target == target;

  @override
  int get hashCode => Object.hash(super.hashCode, target);
}

/// [frame] with an end for each link. Nocterm resets the style after each text that has one, but a reset does not
/// end a link.
String closeLinks(String frame) =>
    frame.contains('\x1b]8;') ? frame.replaceAll(TextStyle.reset, '\x1b]8;;\x1b\\${TextStyle.reset}') : frame;

/// What a click on a link to [href] opens, or null when that is no address that a terminal can open, such as a
/// path. All signs but printable ASCII are encoded, so a link cannot send control codes to the terminal.
String? linkTarget(String href) {
  if (!RegExp('^(https?|mailto|file):', caseSensitive: false).hasMatch(href)) return null;
  return href.replaceAllMapped(RegExp(r'[^\x21-\x7e]', unicode: true), (sign) => Uri.encodeComponent(sign[0]!));
}

/// Whether the terminal of [env] is known to open links. Others may show only the text, so there the address must
/// stay on the screen. tmux and screen drop links in many setups.
bool opensLinks(Map<String, String> env) {
  final term = env['TERM'] ?? '';
  if (env.containsKey('TMUX') || term.startsWith('tmux') || term.startsWith('screen')) return false;
  const programs = {
    'ghostty', 'herdr', 'rex', 'kitty', 'wezterm', 'warpterminal', 'iterm.app', 'alacritty', 'vscode', 'zed', //
  };
  return programs.contains(env['TERM_PROGRAM']?.toLowerCase()) ||
      const {'xterm-ghostty', 'xterm-kitty', 'alacritty'}.contains(term) ||
      env.containsKey('WT_SESSION');
}

/// Tells the components below whether the terminal opens links ([opensLinks]).
class LinkScope extends InheritedComponent {
  const LinkScope({super.key, required this.opens, required super.child});

  final bool opens;

  static bool of(BuildContext context) => context.dependOnInheritedComponentOfExactType<LinkScope>()?.opens ?? false;

  @override
  bool updateShouldNotify(LinkScope oldComponent) => opens != oldComponent.opens;
}
