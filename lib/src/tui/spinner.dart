import 'dart:async';

import 'package:nocterm/nocterm.dart';

import 'theme.dart';

/// The `⠋ Working` line, or another [label], as pi's loader: braille dots every 80 ms. It has its
/// own state, so a frame rebuilds this line and not the transcript.
class Spinner extends StatefulComponent {
  const Spinner({super.key, this.label = 'Working'});

  final String label;

  @override
  State<Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<Spinner> {
  static const _frames = ['⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏'];
  int _frame = 0;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 80), (_) => setState(() => _frame++));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  // A blank row below it; the transcript ends with one.
  @override
  Component build(BuildContext context) => Text(
    ' ${_frames[_frame % _frames.length]} ${component.label}\n',
    style: TextStyle(color: Palette.of(context).dim),
  );
}
