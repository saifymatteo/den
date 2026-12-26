import 'dart:io';

/// The variables of `<dataDir>/.env` that [env] does not set. A variable of
/// the real environment always wins. No file gives none.
///
/// The format is the one of pi's `~/.pi/agent/.env`: `NAME=value` lines, `#`
/// comment lines, optional quotes around the value, and `$NAME` or `${NAME}`
/// in it. A reference that is missing or circular stays as it is.
Map<String, String> readDotEnv(String dataDir, Map<String, String> env) {
  final file = File('$dataDir${Platform.pathSeparator}.env');
  if (!file.existsSync()) return const {};
  final raw = <String, String>{};
  for (final line in file.readAsLinesSync().map((l) => l.trim())) {
    final equals = line.indexOf('=');
    if (line.startsWith('#') || equals <= 0) continue;
    raw[line.substring(0, equals).trim()] = _unquote(line.substring(equals + 1).trim());
  }

  String expand(String value, Set<String> open) => value.replaceAllMapped(_reference, (match) {
    final name = match[1] ?? match[2]!;
    if (env[name] case final String set) return set;
    final other = raw[name];
    return other == null || open.contains(name) ? match[0]! : expand(other, {...open, name});
  });

  return {
    for (final MapEntry(key: name, :value) in raw.entries)
      if (!env.containsKey(name)) name: expand(value, {name}),
  };
}

final _reference = RegExp(r'\$([A-Za-z_][A-Za-z0-9_]*)|\$\{([A-Za-z_][A-Za-z0-9_]*)\}');

String _unquote(String value) {
  if (value.length < 2) return value;
  final quote = value[0];
  return (quote == '"' || quote == "'") && value.endsWith(quote) ? value.substring(1, value.length - 1) : value;
}
