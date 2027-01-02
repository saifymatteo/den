import '../lua/host.dart' show HostError, LuaExtension;
import 'commands.dart';
import 'command_list.dart';
import 'control_characters.dart';
import 'extensions.dart' show Handler;
import 'given.dart';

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
    final fields = fieldsOf('the options', options ?? const {}, const {
      'argument',
      'description',
      'inline',
      'subcommands',
    });
    final subcommands = listOf('subcommands', fields['subcommands'] ?? const []);
    if (fields['argument'] != null && subcommands.isNotEmpty) {
      throw HostError('argument and subcommands exclude each other');
    }
    final runs = <String, Handler>{};
    final choices = <String?, _Choices>{};

    Argument? argumentOf(String? subcommand, Object? declared) {
      if (declared == null) return null;
      final what = subcommand == null ? 'the argument' : 'the argument of "$subcommand"';
      final fields = fieldsOf(what, declared, const {'choices', 'description', 'name', 'required'});
      final (name, description) = (lineOf(what, 'name', fields), lineOf(what, 'description', fields));
      if (fields['choices'] case final given?) {
        final function = functionOf(ext, given);
        final fixed = function == null ? _choicesFrom(given) : const <Choice>[];
        choices[subcommand] = function == null
            ? () async => fixed
            : () async => _choicesFrom(await function.call(const []));
      }
      return Argument(
        name,
        description: description,
        required: flagOf('required', fields),
        hasChoices: choices.containsKey(subcommand),
      );
    }

    Subcommand subcommandOf(Object? declared) {
      final fields = fieldsOf('a subcommand', declared, const {'argument', 'description', 'name', 'run'});
      final name = lineOf('a subcommand', 'name', fields);
      if (name.contains('  ')) throw HostError('the name "$name" must be words with one space between');
      final what = 'the subcommand "$name"';
      if (runs.containsKey(name)) throw HostError('two subcommands have the name "$name"');
      runs[name] = functionOf(ext, fields['run']) ?? (throw HostError('$what needs a function run'));
      return Subcommand(
        name,
        description: lineOf(what, 'description', fields),
        argument: argumentOf(name, fields['argument']),
      );
    }

    final description = fields['description'];
    if (description is! String?) throw HostError('description must be a string');
    final command = Command(
      name,
      description: description,
      inline: flagOf('inline', fields),
      argument: argumentOf(null, fields['argument']),
      subcommands: [for (final subcommand in subcommands) subcommandOf(subcommand)],
    );
    return ExtensionCommand._(command, run, runs, choices);
  }

  /// The choices of now for the argument of [subcommand], or of the command itself; none for free text. Throws
  /// `LuaError` or [HostError] when the function of the extension fails.
  Future<List<Choice>> choicesOf(String? subcommand) async => await _choices[subcommand]?.call() ?? const [];

  /// Runs [call], which has no problem. Gives what the command returned: a text, a [CommandList], or null. Throws
  /// `LuaError` when the function fails, and [HostError] for a wrong list.
  Future<Object?> execute(CommandCall call) async {
    final function = _subcommands[call.subcommand?.name] ?? run;
    final answer = await function.call([call.value]);
    return switch (answer) {
      Map() || List() => CommandList.from(function.extension, answer),
      String() => answer,
      _ => null,
    };
  }
}

typedef _Choices = Future<List<Choice>> Function();

/// Checks the choices that an extension gave, each a text, a number or `{value, description}`.
List<Choice> _choicesFrom(Object? choices) => [
  for (final choice in listOf('choices', choices))
    if (choice is Map)
      if (fieldsOf('a choice', choice, const {'description', 'value'}) case {'value': final value})
        Choice(_value(value), description: _descriptionOf(choice['description']))
      else
        throw HostError('a choice needs a value')
    else
      Choice(_value(choice)),
];

String _value(Object? value) => switch (value) {
  final num number => '$number',
  final String text when isPlain(text) => text,
  _ => throw HostError('a choice must be a text of one line, without a space at its ends'),
};

/// It can come from a file or a service, so den repairs it where a declaration would be an error.
String? _descriptionOf(Object? description) => switch (description) {
  null => null,
  final String text => text.split(controlCharacters).where((part) => part.isNotEmpty).join(' ').trim(),
  _ => throw HostError('the description of a choice must be a text'),
};
