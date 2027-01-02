import 'dart:math';

import 'package:nocterm/nocterm.dart';

import 'line.dart';
import 'motion.dart';
import 'theme.dart';
import 'transcript.dart';
import 'widgets.dart' show passedTime;

/// The words for a turn, in the order in which they show. No word stands twice, so it always changes to another one.
const workWords = [
  'Cooking', 'Tinkering', 'Pondering', 'Brewing', 'Sketching', 'Weaving', 'Simmering', 'Carving', //
  'Puzzling', 'Baking', 'Polishing', 'Mulling', 'Stitching', 'Kneading', 'Untangling', 'Whittling',
  'Stirring', 'Assembling', 'Musing', 'Sanding', 'Knitting', 'Hammering', 'Sifting', 'Folding',
];

/// The text for the kinds of the `work` message, which the conversation does not show.
const workTexts = {
  'compact': 'Compacting the context',
  'reload': 'Reloading the extensions',
  'summary': 'Summarizing the branch',
};

/// How long a word shows.
const _wordTime = Duration(seconds: 4);

/// The work of the agent now: a turn or other work, and how the last turn ended.
class Work {
  const Work({this.shown, this.since, this.firstWord = 0, this.last, this.now = DateTime.now});

  /// The text for work that the transcript does not show, such as `Compacting the context`. It can be a part of a turn.
  final String? shown;

  /// When the running turn started; null when no turn runs.
  final DateTime? since;

  /// The place in [workWords] of the word that a turn starts with.
  final int firstWord;
  final TurnEnd? last;

  /// The clock.
  final DateTime Function() now;

  bool get runs => since != null || shown != null;

  /// From 1 down to 0 in the two seconds after a turn.
  double get flash {
    final last = this.last;
    if (runs || last == null) return 0;
    return max(0, 1 - now().difference(last.at).inMilliseconds / 2000);
  }

  bool get moves => runs || flash > 0;

  /// `Cooking · 12s`, then `✓ done · 14s` or `✗ stopped · 14s`; empty before the first turn.
  String get text => switch ((shown, since, last)) {
    (final shown?, _, _) => shown,
    (_, final since?, _) => _wordAndTime(now().difference(since)),
    (_, _, final last?) => '${last.failed ? '✗ stopped' : '✓ done'} · ${passedTime(last.took)}',
    _ => '',
  };

  String _wordAndTime(Duration passed) {
    final changes = passed.inSeconds ~/ _wordTime.inSeconds;
    return '${workWords[(firstWord + changes) % workWords.length]} · ${passedTime(passed)}';
  }
}

/// The rule above the input, [width] wide. While the agent works, a light runs along it. With [showText] it has
/// the text of [work].
class GlowRule extends StatelessComponent {
  const GlowRule({super.key, required this.work, required this.width, required this.showText});

  final Work work;
  final int width;
  final bool showText;

  /// The pieces of the rule at both sides of the text.
  static const _end = 2;

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final motion = Motion.of(context);
    final ended = work.last?.failed ?? false ? palette.bad : palette.good;
    return Live(
      moving: () => work.moves,
      builder: (context, seconds) {
        // At least a third of the rule stays.
        final text = showText ? cutText(work.text, width * 2 ~/ 3) : '';
        final label = text.isEmpty ? '' : ' $text ';
        final before = max(0, width - textWidth(label) - _end);
        Color colorAt(int x) => work.runs
            ? _light(x, seconds, motion, palette)
            : mixColors(palette.dim, ended, motion == Motion.off ? 0 : work.flash);
        return partLine(width, [
          ..._rule(0, before, colorAt),
          (label, TextStyle(color: work.runs ? palette.accent : ended)),
          ..._rule(width - _end, width, colorAt),
        ], const []);
      },
    );
  }

  /// The rule from column [from] to [to], with one part for neighbours of one color.
  static List<LinePart> _rule(int from, int to, Color Function(int x) colorAt) {
    final parts = <LinePart>[];
    var start = from;
    for (var x = from + 1; x <= to; x++) {
      if (x < to && colorAt(x) == colorAt(start)) continue;
      parts.add(('━' * (x - start), TextStyle(color: colorAt(start))));
      start = x;
    }
    return parts;
  }

  Color _light(int x, double seconds, Motion motion, Palette palette) {
    final share = switch (motion) {
      Motion.off => 1.0,
      Motion.calm => 0.4 + 0.3 * sin(seconds * 2),
      Motion.full => 0.15 + 0.85 * exp(-pow((x - (seconds * 34 % (width + 30) - 15)) / 8, 2)),
    };
    return mixColors(palette.line, palette.accent, share);
  }
}
