import '../lua/host.dart' show HostError, LuaExtension;
import 'commands.dart';
import 'extensions.dart' show Handler;

/// A [Command] that an extension registered, with the functions that it gave.
class ExtensionCommand {
  final Command command;
  final Handler run;

  /// The functions of the subcommands, by name.
  final Map<String, Handler> _subcommands;

  /// What gives the choices, by subcommand; null is the command itself.
  final Map<String?, _Choices> _choices;
  ExtensionCommand._(this.command, this.run, this._subcommands, this._choices);

  /// Reads what [ext] gave to `den.command`. Throws [HostError] for a wrong declaration.
  factory ExtensionCommand.declare(LuaExtension ext, String name, Handler run, Object? options) {
    try {
      return ExtensionCommand._declare(ext, name, run, options);
    } on HostError catch (e) {
      throw HostError('den.command: ${e.message}');
    }
  }

  factory ExtensionCommand._declare(LuaExtension ext, String name, Handler run, Object? options) {
    final fields = _fields('the options', options ?? const {}, const {
      'argument',
      'description',
      'inline',
      'subcommands',
    });
    final subcommands = _list('subcommands', fields['subcommands'] ?? const []);
    if (fields['argument'] != null && subcommands.isNotEmpty) {
      throw HostError('argument and subcommands exclude each other');
    }
    final runs = <String, Handler>{};
    final choices = <String?, _Choices>{};

    Argument? argumentOf(String? subcommand, Object? declared) {
      if (declared == null) return null;
      final what = subcommand == null ? 'the argument' : 'the argument of "$subcommand"';
      final fields = _fields(what, declared, const {'choices', 'description', 'name', 'required'});
      final (name, description) = (_text(what, 'name', fields), _text(what, 'description', fields));
      if (fields['choices'] case final given?) {
        final function = _function(ext, given);
        final fixed = function == null ? _choicesFrom(given) : const <Choice>[];
        choices[subcommand] = function == null
            ? () async => fixed
            : () async => _choicesFrom(await function.call(const []));
      }
      return Argument(
        name,
        description: description,
        required: _flag('required', fields),
        hasChoices: choices.containsKey(subcommand),
      );
    }

    Subcommand subcommandOf(Object? declared) {
      final fields = _fields('a subcommand', declared, const {'argument', 'description', 'name', 'run'});
      final name = _text('a subcommand', 'name', fields);
      if (name.contains('  ')) throw HostError('the name "$name" must be words with one space between');
      final what = 'the subcommand "$name"';
      if (runs.containsKey(name)) throw HostError('two subcommands have the name "$name"');
      runs[name] = _function(ext, fields['run']) ?? (throw HostError('$what needs a function run'));
      return Subcommand(
        name,
        description: _text(what, 'description', fields),
        argument: argumentOf(name, fields['argument']),
      );
    }

    final description = fields['description'];
    if (description is! String?) throw HostError('description must be a string');
    final command = Command(
      name,
      description: description,
      inline: _flag('inline', fields),
      argument: argumentOf(null, fields['argument']),
      subcommands: [for (final subcommand in subcommands) subcommandOf(subcommand)],
    );
    return ExtensionCommand._(command, run, runs, choices);
  }

  /// The choices of now for the argument of [subcommand], or of the command itself; none for free text. Throws
  /// `LuaError` or [HostError] when the function of the extension fails.
  Future<List<Choice>> choicesOf(String? subcommand) async => await _choices[subcommand]?.call() ?? const [];

  /// Runs [call], which has no problem.
  Future<Object?> execute(CommandCall call) => (_subcommands[call.subcommand?.name] ?? run).call([call.value]);
}

typedef _Choices = Future<List<Choice>> Function();

/// The function behind [value]: the prelude sends `{function = <id>}` for one.
Handler? _function(LuaExtension ext, Object? value) => switch (value) {
  {'function': final int id} => Handler(ext, id),
  _ => null,
};

Map<Object?, Object?> _fields(String what, Object? value, Set<String> known) {
  if (value is! Map) throw HostError('$what must be a table');
  for (final field in value.keys) {
    if (known.contains(field)) continue;
    final verb = what.endsWith('options') ? 'have' : 'has';
    throw HostError('$what $verb an unknown field "$field"; known: ${known.join(', ')}');
  }
  return value;
}

/// Lua has one empty table for a list and an object.
List<Object?> _list(String what, Object? value) => switch (value) {
  final List<Object?> list => list,
  Map(isEmpty: true) => const [],
  _ => throw HostError('$what must be a list'),
};

String _text(String what, String field, Map<Object?, Object?> fields) {
  final article = field == 'name' ? 'a name' : 'a $field';
  return switch (fields[field]) {
    final String text when _isPlain(text) => text,
    _ => throw HostError('$what needs $article: a text of one line'),
  };
}

bool _flag(String field, Map<Object?, Object?> fields) => switch (fields[field]) {
  null => false,
  final bool flag => flag,
  _ => throw HostError('$field must be true or false'),
};

/// Whether the user can type [text] as it is, and a terminal can show it.
bool _isPlain(String text) => text.isNotEmpty && text.trim() == text && !text.contains(RegExp(r'[\x00-\x1f\x7f-\x9f]'));

/// Checks the choices that an extension gave, each a text, a number or `{value, description}`.
List<Choice> _choicesFrom(Object? choices) => [
  for (final choice in _list('choices', choices))
    if (choice is Map)
      if (_fields('a choice', choice, const {'description', 'value'}) case {'value': final value})
        Choice(_value(value), description: _descriptionOf(choice['description']))
      else
        throw HostError('a choice needs a value')
    else
      Choice(_value(choice)),
];

String _value(Object? value) => switch (value) {
  final num number => '$number',
  final String text when _isPlain(text) => text,
  _ => throw HostError('a choice must be a text of one line, without a space at its ends'),
};

/// It can come from a file or a service, so den repairs it where a declaration would be an error.
String? _descriptionOf(Object? description) => switch (description) {
  null => null,
  final String text => text.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f]+'), ' ').trim(),
  _ => throw HostError('the description of a choice must be a text'),
};
