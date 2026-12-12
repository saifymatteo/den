import 'dart:io';

import 'package:den/den.dart';

Future<void> main(List<String> args) async {
  final code = await runCli(args);
  await Future.wait([stdout.flush(), stderr.flush()]);
  exit(code);
}
