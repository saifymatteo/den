/// Runs den as a process of its own, for tests that need a second one. It prints `pid <its
/// process id>` first: `dart` can start this program as a child, so the id that the test knows can be another one.
library;

import 'dart:io';

import 'package:den/den.dart';

Future<void> main(List<String> args) async {
  // `dart` can have left its own text in the line.
  stdout.writeln('\npid $pid');
  await stdout.flush();
  exit(await runCli(args));
}
