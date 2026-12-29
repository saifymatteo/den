import 'package:nocterm/nocterm.dart';

/// A tinted part of the transcript over its whole width, with a bar at the left. The two colors tell who it is
/// from: the user, an extension or a tool. What the model says has no band.
class Band extends StatelessComponent {
  const Band({super.key, required this.bar, required this.background, required this.child, this.blankRows = 0});

  final Color bar;
  final Color background;

  /// The blank rows above and below [child].
  final int blankRows;
  final Component child;

  @override
  Component build(BuildContext context) => Container(
    color: background,
    child: Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(left: 2, right: 1, top: blankRows.toDouble(), bottom: blankRows.toDouble()),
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
