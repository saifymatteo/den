import 'dart:async';

import 'package:nocterm/nocterm.dart';

/// How much the screen moves: the option `motion` of den. [interval] is the time between two frames of a turn; with
/// [off] only the time counts.
enum Motion {
  full(Duration(milliseconds: 60)),
  calm(Duration(milliseconds: 250)),
  off(Duration(seconds: 1));

  const Motion(this.interval);
  final Duration interval;

  /// The motion with the name [option]; [full] for any other value.
  static Motion named(Object? option) => values.asNameMap()[option] ?? full;

  static Motion of(BuildContext context) =>
      context.dependOnInheritedComponentOfExactType<MotionScope>()?.motion ?? full;
}

/// Gives [motion] to the components below.
class MotionScope extends InheritedComponent {
  const MotionScope({super.key, required this.motion, required super.child});

  final Motion motion;

  @override
  bool updateShouldNotify(MotionScope oldComponent) => motion != oldComponent.motion;
}

/// Draws [builder] again and again while [moving]. It has its own state, so a frame does not rebuild the transcript,
/// and at rest den sends nothing to the terminal.
class Live extends StatefulComponent {
  const Live({super.key, required this.moving, required this.builder});

  final bool Function() moving;

  /// Gets the seconds since the first frame.
  final Component Function(BuildContext context, double seconds) builder;

  @override
  State<Live> createState() => _LiveState();
}

class _LiveState extends State<Live> {
  final _clock = Stopwatch()..start();
  Timer? _timer;
  Duration? _interval;

  /// Starts, changes or stops the timer.
  void _follow(Duration? interval) {
    if (interval == _interval) return;
    _timer?.cancel();
    _interval = interval;
    _timer = interval == null ? null : Timer.periodic(interval, (_) => setState(() {}));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    _follow(component.moving() ? Motion.of(context).interval : null);
    return component.builder(context, _clock.elapsedMilliseconds / 1000);
  }
}

/// Draws [builder] with [value], and slides to a new one.
class Slide extends StatefulComponent {
  const Slide({super.key, required this.value, required this.builder});

  final double value;
  final Component Function(BuildContext context, double shown) builder;

  @override
  State<Slide> createState() => _SlideState();
}

class _SlideState extends State<Slide> {
  late double _shown = component.value;
  Timer? _timer;

  void _step(Timer timer) => setState(() {
    final rest = component.value - _shown;
    _shown = rest.abs() < 0.005 ? component.value : _shown + rest * 0.2;
  });

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Component build(BuildContext context) {
    if (Motion.of(context) == Motion.off) _shown = component.value;
    if (_shown == component.value) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(Motion.full.interval, _step);
    }
    return component.builder(context, _shown);
  }
}

/// [from] mixed with [to] by [share], in few steps: neighbours with one color are one piece for the terminal.
Color mixColors(Color from, Color to, double share) {
  const steps = 12;
  return Color.lerp(from, to, (share.clamp(0, 1) * steps).round() / steps)!;
}
