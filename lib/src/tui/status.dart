import 'package:nocterm/nocterm.dart';

import 'format.dart';
import 'look.dart';

const _grey = TextStyle(color: Colors.grey);

/// An item of `den.ui.status`. The position is `left`, `right` or `bar`.
typedef StatusItem = ({String id, String text, String position, Color? color});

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

  void _set(String id, String text, Object? position, Object? color) =>
      _items[id] = (id: id, text: text, position: '${position ?? 'left'}', color: hexColor(color));

  Iterable<StatusItem> at(String position) => _items.values.where((item) => item.position == position);
}

/// The first line of the screen: `den ~/project · branch · session name`.
class Header extends StatelessComponent {
  const Header({super.key, required this.session, required this.home});

  final Map<String, Object?> session;

  /// The home directory, which shows as `~`; null shows full paths.
  final String? home;

  @override
  Component build(BuildContext context) {
    final place = ['den ${_tilde('${session['cwd']}')}', ?session['branch'], ?session['name']].join(' · ');
    return Row(
      children: [Expanded(child: Text(' $place', style: _grey, maxLines: 1))],
    );
  }

  /// [path] with the home directory as `~`.
  String _tilde(String path) {
    final home = this.home;
    if (home == null || home.isEmpty || !path.startsWith(home)) return path;
    final rest = path.substring(home.length);
    // `/home/me2` is not inside `/home/me`.
    return rest.isEmpty || rest.startsWith('/') || rest.startsWith(r'\') ? '~$rest' : path;
  }
}

/// The rule above the input. Bar status items sit in it, as in pi:
/// `── ● READY 〉 model · level ─────`, each item in its own color.
class StatusRule extends StatelessComponent {
  const StatusRule({super.key, required this.status, required this.look});

  final StatusItems status;
  final Look look;

  @override
  Component build(BuildContext context) {
    final items = status.at('bar');
    if (items.isEmpty) return const Divider();
    final fallback = look.color('bar', 'color') ?? Colors.grey;
    return Row(
      children: [
        RichText(
          maxLines: 1,
          text: TextSpan(
            children: [
              const TextSpan(text: '── ', style: _grey),
              for (final (i, item) in items.indexed) ...[
                if (i > 0) const TextSpan(text: ' '),
                TextSpan(
                  text: item.text,
                  style: TextStyle(color: item.color ?? fallback, backgroundColor: look.color('bar', 'background')),
                ),
              ],
              const TextSpan(text: ' '),
            ],
          ),
        ),
        Expanded(child: Divider()),
      ],
    );
  }
}

/// One row of chips, wrapped when the screen is narrow: the left status
/// items, the context meter; at the right end the right status items and
/// `(provider) model • level`. Each item has the color its extension gave.
/// The items in [replaced] are left out; `meter` is the context meter.
class Footer extends StatelessComponent {
  const Footer({
    super.key,
    required this.session,
    required this.status,
    required this.meter,
    required this.look,
    required this.replaced,
  });

  final Map<String, Object?> session;
  final StatusItems status;
  final Map<String, Object?>? meter;
  final Look look;
  final Set<Object?> replaced;

  @override
  Component build(BuildContext context) {
    List<InlineSpan> chips(String position) => [
      for (final item in status.at(position))
        if (!replaced.contains(item.id))
          TextSpan(
            text: item.text,
            style: TextStyle(color: item.color ?? Colors.grey),
          ),
    ];
    final separator = TextSpan(text: ' ${look['footer']?['separator'] ?? '·'} ', style: _grey);
    List<InlineSpan> join(List<InlineSpan> chips) => [
      for (final (i, chip) in chips.indexed) ...[if (i > 0) separator, chip],
    ];
    final (provider, model, level) = (session['provider'], session['model'], session['level']);
    final right = [
      ...chips('right'),
      if (look['footer']?['model'] != false)
        TextSpan(
          text: provider == null ? 'no model' : ['($provider)${model == null ? '' : ' $model'}', ?level].join(' • '),
          style: _grey,
        ),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: RichText(
            text: TextSpan(children: join([...chips('left'), if (!replaced.contains('meter')) ?_meterChip()])),
          ),
        ),
        if (right.isNotEmpty)
          RichText(
            text: TextSpan(
              children: [
                const TextSpan(text: ' '),
                ...join(right),
                // A drag cannot select the last column of the screen.
                const TextSpan(text: ' '),
              ],
            ),
          ),
      ],
    );
  }

  /// The context use as a bar and numbers, `█▌       15.9% of 1.0M`, in the
  /// colors and with the 50% and 70% limits of pi-atelier; null with no limit.
  InlineSpan? _meterChip() {
    final (used, limit) = (meter?['used'], meter?['limit']);
    if (used is! num || limit is! num || limit <= 0) return null;
    final percent = used / limit * 100;
    final color = percent >= 70
        ? const Color(0xff5d73)
        : percent >= 50
        ? const Color(0xff9f43)
        : const Color(0x6ea8fe);
    const cells = 8;
    final eighths = (percent.clamp(0, 100) / 100 * cells * 8).round();
    final bar = '█' * (eighths ~/ 8) + const ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'][eighths % 8];
    return TextSpan(
      children: [
        TextSpan(
          text: bar.padRight(cells),
          style: TextStyle(color: color, backgroundColor: const Color(0x3a3d42)),
        ),
        TextSpan(
          text: ' ${percent.toStringAsFixed(1)}%',
          style: TextStyle(color: color),
        ),
        TextSpan(text: ' of ${formatTokens(limit.toInt())}', style: _grey),
      ],
    );
  }
}
