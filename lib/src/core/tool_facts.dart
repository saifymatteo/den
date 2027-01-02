/// How the calls of a tool show: what an extension gives with `den.tool` for the clients (ADR 0044). The model never
/// gets it.
library;

import '../lua/host.dart' show HostError;
import 'given.dart';

/// Checks the facts in [args] of `den.tool` and gives them as the clients get them: `{words, subject, top_level, open}`,
/// each only when it is there, and `subject` always as a list.
Map<String, Object?> toolFacts(Map<String, Object?> args) => {
  if (args['words'] case final words?) 'words': _words(words),
  if (args['subject'] case final subject?) 'subject': _subject(subject),
  for (final name in const ['top_level', 'open'])
    if (args[name] case final value?) name: _yesOrNo(name, value),
};

bool _yesOrNo(String name, Object given) =>
    given is bool ? given : throw HostError('den.tool: $name must be true or false');

const _wordNames = {'verb', 'one', 'many'};

Map<String, String> _words(Object given) {
  final fields = fieldsOf('den.tool: words', given, _wordNames);
  return {
    for (final name in _wordNames)
      name: switch (fields[name]) {
        final String word when isPlain(word) => word,
        _ => throw HostError('den.tool: words.$name must be a text of one line'),
      },
  };
}

List<String> _subject(Object given) {
  final templates = given is String ? [given] : asList(given);
  if (templates == null || templates.isEmpty || !templates.every((t) => t is String && isPlain(t))) {
    throw HostError('den.tool: subject must be a template of one line, or a list of them');
  }
  return templates.cast<String>();
}
