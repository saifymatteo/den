import 'package:nocterm/nocterm.dart';

/// A tinted part of the transcript over its whole width, with a bar at the left and a blank row above and below.
/// The two colors tell who it is from: the user, an extension or a tool. What the model says has no band.
class Band extends StatelessComponent {
  const Band({super.key, required this.bar, required this.background, this.hasTopRow = true, required this.child});

  final Color bar;
  final Color background;

  /// Whether the band adds the blank row above. Without it, [child] starts with one.
  final bool hasTopRow;

  final Component child;

  @override
  Component build(BuildContext context) => Container(
    color: background,
    child: Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(left: 2, right: 1, top: hasTopRow ? 1 : 0, bottom: 1),
          // The row makes the band as wide as the transcript.
          child: Row(children: [Expanded(child: child)]),
        ),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: VerticalDivider(color: bar, style: DividerStyle.bold),
        ),
      ],
    ),
  );
}
