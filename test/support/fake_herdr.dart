// A fake `herdr` for tests: each run appends {args} as one JSON line to
// `<exe>.calls.jsonl` and exits 0. With `<exe>.slow` present it waits that many
// milliseconds first.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final exe = Platform.resolvedExecutable;
  final slow = File('$exe.slow');
  if (slow.existsSync()) await Future<void>.delayed(Duration(milliseconds: int.parse(slow.readAsStringSync())));
  File('$exe.calls.jsonl').writeAsStringSync('${jsonEncode({'args': args})}\n', mode: FileMode.append);
}
