import 'dart:async';
import 'dart:ffi';
import 'dart:io';

/// Calls [end] for each signal that asks den to end: SIGTERM, SIGHUP (a closed
/// terminal) and, with [interrupt], SIGINT. Windows has no SIGTERM to watch.
///
/// A signal that den was started to ignore stays ignored, so `nohup den -p`
/// goes on after a logout.
List<StreamSubscription<ProcessSignal>> onEndSignal(
  void Function(ProcessSignal signal) end, {
  required bool interrupt,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watch,
}) => [
  for (final signal in [
    if (interrupt) ProcessSignal.sigint,
    if (!Platform.isWindows) ProcessSignal.sigterm,
    ProcessSignal.sighup,
  ])
    if (watch != null) watch(signal).listen(end) else if (!_isIgnored(signal)) signal.watch().listen(end),
];

/// Runs [body]. After the reader of stdout is gone, such as a closed terminal, a write fails in the zone that wrote
/// first. Nobody can catch that error, and it would end den before its processes. So this calls [onGone] instead.
T? survivingClosedOutput<T>(T Function() body, {required void Function() onGone}) {
  final outer = Zone.current;
  stdout.done.ignore(); // The same error again.
  return runZonedGuarded(body, (error, stack) {
    // Only stdout and stderr have no path.
    if (error case FileSystemException(path: '')) return onGone();
    outer.handleUncaughtError(error, stack);
  });
}

typedef _Handler = Pointer<Void>;

/// Whether the parent process made den ignore [signal]. C tells the old handler only when it sets one.
bool _isIgnored(ProcessSignal signal) {
  if (Platform.isWindows) return false;
  final set = DynamicLibrary.process()
      .lookupFunction<_Handler Function(Int, _Handler), _Handler Function(int, _Handler)>('signal');
  final ignore = _Handler.fromAddress(1); // SIG_IGN
  final old = set(signal.signalNumber, ignore);
  if (old != ignore) set(signal.signalNumber, old);
  return old == ignore;
}
