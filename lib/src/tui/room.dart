import 'dart:math';

import 'package:nocterm/nocterm.dart';

import 'glow_rule.dart' show Work;
import 'motion.dart';
import 'theme.dart';

enum _Kind { wall, floor, cord, shade, bulb, wood, screen, sky, moon, star, bookA, bookB }

typedef _Box = (int x, int y, int width, int height, _Kind kind);

/// A picture of a room at night, in half blocks: a desk under a lamp, a window and books. The lamp is on while the
/// agent works, and lines run over the screen on the desk. At rest the lamp is low and nothing moves.
class Room extends StatelessComponent {
  const Room({super.key, required this.work});

  final Work work;

  static const _width = 37;

  /// In half rows.
  static const _height = 10;

  /// The bulb.
  static const _lamp = (x: 18, y: 3);

  /// What stands in the room; a later box covers an earlier one.
  static const _boxes = <_Box>[
    (0, 9, _width, 1, _Kind.floor),
    (3, 2, 7, 5, _Kind.wood),
    (4, 3, 5, 3, _Kind.sky),
    (7, 3, 1, 1, _Kind.moon),
    (4, 4, 1, 1, _Kind.star),
    (6, 5, 1, 1, _Kind.star),
    (18, 0, 1, 2, _Kind.cord),
    (17, 2, 3, 1, _Kind.shade),
    (16, 3, 5, 1, _Kind.shade),
    (18, 3, 1, 1, _Kind.bulb),
    (27, 4, 8, 1, _Kind.wood),
    (28, 2, 1, 2, _Kind.bookA),
    (29, 2, 1, 2, _Kind.bookB),
    (30, 3, 1, 1, _Kind.bookA),
    (32, 2, 1, 2, _Kind.bookB),
    (33, 2, 1, 2, _Kind.bookA),
    (12, 7, 14, 1, _Kind.wood),
    (13, 8, 1, 2, _Kind.wood),
    (24, 8, 1, 2, _Kind.wood),
    (16, 5, 5, 2, _Kind.screen),
  ];

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final motion = Motion.of(context);
    return Live(
      moving: () => work.moves,
      builder: (context, seconds) {
        final power = _power(motion);
        Color pixel(int x, int y) => _pixel(x, y, power, seconds, motion, palette);
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var y = 0; y < _height; y += 2)
              RichText(
                maxLines: 1,
                text: TextSpan(
                  children: [
                    for (var x = 0; x < _width; x++)
                      TextSpan(
                        text: '▀',
                        style: TextStyle(color: pixel(x, y), backgroundColor: pixel(x, y + 1)),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  /// How strong the lamp is, from 0 to 1. It fades in and out, and does not flicker: that looks like a fire.
  double _power(Motion motion) {
    const low = 0.25;
    if (motion == Motion.off) return work.runs ? 1 : low;
    if (!work.runs) return low + (1 - low) * work.flash;
    final since = work.since;
    if (since == null) return 1;
    return low + (1 - low) * min(1, DateTime.now().difference(since).inMilliseconds / 600);
  }

  Color _pixel(int x, int y, double power, double seconds, Motion motion, Palette palette) {
    final (left, top, _, _, kind) = _boxes.lastWhere(
      (box) => x >= box.$1 && x < box.$1 + box.$3 && y >= box.$2 && y < box.$2 + box.$4,
      orElse: () => (0, 0, _width, _height, _Kind.wall),
    );
    // The light falls in a cone below the lamp, and a little of it reaches the whole room.
    final (dx, dy) = (x - _lamp.x, y - _lamp.y);
    final cone = dy <= 0 ? 0.0 : exp(-pow(dx / (2.5 + dy * 1.5), 2)) * exp(-dy / 14);
    final glow = 0.45 * exp(-(dx * dx / 91 + dy * dy / 14));
    Color lit(Color dark, Color bright) => mixColors(dark, bright, power * min(1, cone + glow));
    return switch (kind) {
      _Kind.wall => lit(const Color(0x211c1a), palette.accent),
      _Kind.floor => lit(const Color(0x33261b), const Color(0xc98a4b)),
      _Kind.cord => const Color(0x4a403a),
      _Kind.shade => mixColors(const Color(0x4f3a2b), const Color(0xa8552a), power),
      _Kind.bulb => mixColors(const Color(0x8a6a40), const Color(0xfff0c8), power),
      _Kind.wood => lit(const Color(0x4a3524), const Color(0x8a5a30)),
      _Kind.sky => const Color(0x1b2740),
      _Kind.moon => const Color(0xe8e4d0),
      _Kind.star => const Color(0x7f90b8),
      _Kind.bookA => lit(const Color(0x4f6a55), palette.good),
      _Kind.bookB => lit(const Color(0x6a4038), palette.bad),
      _Kind.screen => _screen(x - left, y - top, seconds, motion, palette),
    };
  }

  /// Lines of text that run over the screen on the desk.
  Color _screen(int x, int y, double seconds, Motion motion, Palette palette) {
    const dark = Color(0x1d2a38);
    if (!work.runs) return dark;
    final step = switch (motion) {
      Motion.full => (seconds * 5).floor(),
      Motion.calm => (seconds * 1.5).floor(),
      Motion.off => 0,
    };
    return (x * 3 + (y + step) * 5 + step ~/ 3) % 7 < 4 ? palette.info : dark;
  }
}
