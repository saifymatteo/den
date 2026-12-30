import 'package:nocterm/nocterm.dart';

import 'format.dart';
import 'theme.dart';

/// An item of `den.ui.status`. The position is `left` or `right`.
typedef StatusItem = ({String id, String text, String position, Object? color});

/// The status items of the extensions.
class StatusItems {
  final _items = <String, StatusItem>{};

  /// Takes the items of a `session` message in place of the old ones.
  void start(Map<String, Object?> info) {
    final positions = (info['status_positions'] as Map?) ?? {};
    final colors = (info['status_colors'] as Map?) ?? {};
    _items.clear();
    for (final MapEntry(:key, :value) in ((info['status'] as Map?) ?? {}).entries) {
      _set('$key', '$value', positions[key], colors[key]);
    }
  }

  void receive(Map<String, Object?> m) {
    if (m['type'] != 'status') return;
    final (id, text) = ('${m['id']}', m['text'] as String?);
    text == null ? _items.remove(id) : _set(id, text, m['position'], m['color']);
  }

  /// Shows an item of the TUI itself, or removes it when [text] is null.
  void showOwn(String id, String? text, {String color = 'dim'}) =>
      text == null ? _items.remove('den/$id') : _set('den/$id', text, 'left', color);

  void _set(String id, String text, Object? position, Object? color) =>
      _items[id] = (id: id, text: text, position: '${position ?? 'left'}', color: color);

  /// The items at [position] as text, each in the color its extension gave, without those in [replaced].
  List<InlineSpan> chips(String position, Set<Object?> replaced, Palette palette) => [
    for (final item in _items.values)
      if (item.position == position && !replaced.contains(item.id))
        TextSpan(
          text: item.text,
          style: TextStyle(color: palette.colorOf(item.color) ?? palette.dim),
        ),
  ];
}

/// [path] with the directory [home] as `~`.
String tilde(String path, String? home) {
  if (home == null || home.isEmpty || !path.startsWith(home)) return path;
  final rest = path.substring(home.length);
  // `/home/me2` is not inside `/home/me`.
  return rest.isEmpty || rest.startsWith('/') || rest.startsWith(r'\') ? '~$rest' : path;
}

/// The last line of the screen while no sidebar shows, wrapped when the screen is narrow:
/// `folder · branch · session name`, the left status items and the context meter; at the right end the right
/// status items and `(provider) model • level`. The items in [replaced] are left out; `meter` is the meter.
class Footer extends StatelessComponent {
  const Footer({super.key, required this.session, required this.status, required this.meter, required this.replaced});

  final Map<String, Object?> session;
  final StatusItems status;
  final Map<String, Object?>? meter;
  final Set<Object?> replaced;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final grey = TextStyle(color: palette.dim);
    List<InlineSpan> join(List<InlineSpan> chips) => [
      for (final (i, chip) in chips.indexed) ...[if (i > 0) TextSpan(text: ' · ', style: grey), chip],
    ];
    final folder = '${session['cwd']}'.split(RegExp(r'[/\\]')).last;
    final place = [folder, ?session['branch'], ?session['name']].join(' · ');
    final (provider, model, level) = (session['provider'], session['model'], session['level']);
    // The right end takes at most two thirds, so the place always shows.
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: RichText(
              text: TextSpan(
                children: [
                  const TextSpan(text: ' '),
                  ...join([
                    TextSpan(text: place, style: grey),
                    ...status.chips('left', replaced, palette),
                    if (!replaced.contains('meter')) ?meterChip(meter, palette),
                  ]),
                ],
              ),
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: (constraints.maxWidth * 2 / 3).floorToDouble()),
            child: RichText(
              text: TextSpan(
                children: [
                  const TextSpan(text: ' '),
                  ...join([
                    ...status.chips('right', replaced, palette),
                    TextSpan(
                      text: provider == null
                          ? 'no model'
                          : ['($provider)${model == null ? '' : ' $model'}', ?level].join(' • '),
                      style: grey,
                    ),
                  ]),
                  // A drag cannot select the last column of the screen.
                  const TextSpan(text: ' '),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The context use as a bar and numbers, `█▌       15.9% of 1.0M`: orange from 50%, red from 70%.
/// Null with no limit.
InlineSpan? meterChip(Map<String, Object?>? meter, Palette palette) {
  final (used, limit) = (meter?['used'], meter?['limit']);
  if (used is! num || limit is! num || limit <= 0) return null;
  final percent = used / limit * 100;
  final color = percent >= 70
      ? palette.bad
      : percent >= 50
      ? palette.warning
      : palette.info;
  const cells = 8;
  final eighths = (percent.clamp(0, 100) / 100 * cells * 8).round();
  final bar = '█' * (eighths ~/ 8) + const ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'][eighths % 8];
  return TextSpan(
    children: [
      TextSpan(
        text: bar.padRight(cells),
        style: TextStyle(color: color, backgroundColor: palette.toolBackground),
      ),
      TextSpan(
        text: ' ${percent.toStringAsFixed(1)}%',
        style: TextStyle(color: color),
      ),
      TextSpan(
        text: ' of ${formatTokens(limit.toInt())}',
        style: TextStyle(color: palette.dim),
      ),
    ],
  );
}
