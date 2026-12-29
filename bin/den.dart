import 'dart:io';

import 'package:den/den.dart';

Future<void> main(List<String> args) async {
  final code = await runCli(args);
  try {
    await Future.wait([stdout.flush(), stderr.flush()]);
  } catch (_) {
    // The terminal is gone, and nobody reads the rest.
  }
  exit(code);
}
