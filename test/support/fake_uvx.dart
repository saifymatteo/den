// A fake `uvx` for the daemon tests of hindsight: appends its arguments as one line to `uvx.log`, in the
// directory above its own.
import 'dart:io';

void main(List<String> args) {
  final root = File(Platform.resolvedExecutable).parent.parent;
  File('${root.path}/uvx.log').writeAsStringSync('${args.join(' ')}\n', mode: FileMode.append);
}
