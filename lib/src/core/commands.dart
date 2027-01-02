/// What a command accepts, and what the user typed after its name. The core and its clients read a command in the same
/// way, with the same errors. Pure functions.
library;

/// One value that an argument can have.
class Choice {
  final String value;
  final String? description;

  const Choice(this.value, {this.description});

  factory Choice.fromJson(Map<Object?, Object?> json) =>
      Choice('${json['value']}', description: json['description'] as String?);

  Map<String, Object?> toJson() => {'value': value, 'description': ?description};
}

/// The argument of a command or of a subcommand: all that follows the name.
class Argument {
  final String name;
  final String description;
  final bool required;

  /// Whether it takes only certain values, which the one who has the command knows; else it is free text.
  final bool hasChoices;

  const Argument(this.name, {required this.description, this.required = false, this.hasChoices = false});

  factory Argument.fromJson(Map<Object?, Object?> json) => Argument(
    '${json['name']}',
    description: '${json['description']}',
    required: json['required'] == true,
    hasChoices: json['choices'] == true,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    if (required) 'required': true,
    if (hasChoices) 'choices': true,
  };

  /// Such as `<server>`, or `[server]` when it is not required.
  String get usage => required ? '<$name>' : '[$name]';
}

/// A part of a command with a function of its own, such as `on` of `/mcp on <server>`.
class Subcommand {
  /// One word, or several with one space between them.
  final String name;
  final String description;
  final Argument? argument;

  const Subcommand(this.name, {required this.description, this.argument});

  factory Subcommand.fromJson(Map<Object?, Object?> json) =>
      Subcommand('${json['name']}', description: '${json['description']}', argument: _argumentFrom(json['argument']));

  Map<String, Object?> toJson() => {'name': name, 'description': description, 'argument': ?argument?.toJson()};

  /// Such as `on <server>`.
  String get usage => [name, ?argument?.usage].join(' ');
}

Argument? _argumentFrom(Object? json) => json is Map ? Argument.fromJson(json) : null;

/// Splits a prompt that starts with `/`, such as `/mcp on docs`: any white space ends the name, also a new line.
/// [rest] is null while nothing ends the name. Null for another prompt.
({String name, String? rest})? splitCommand(String prompt) {
  final match = RegExp(r'^/(\S*)(?:\s+([\s\S]*))?$').firstMatch(prompt);
  return match == null ? null : (name: match[1]!, rest: match[2]);
}

/// A command that the user runs as `/name`: one of the core, of the TUI or of an extension. Clients get it in the
/// `commands` message. It has an [argument] or [subcommands], or takes nothing after its name.
class Command {
  final String name;

  /// One line for the popup of `/`.
  final String? description;

  /// Whether the popup also offers it inside a prompt, not only at its start.
  final bool inline;
  final Argument? argument;
  final List<Subcommand> subcommands;

  const Command(this.name, {this.description, this.inline = false, this.argument, this.subcommands = const []});

  factory Command.fromJson(Map<Object?, Object?> json) => Command(
    '${json['name']}',
    description: json['description'] as String?,
    inline: json['inline'] == true,
    argument: _argumentFrom(json['argument']),
    subcommands: [for (final s in (json['subcommands'] as List? ?? const []).cast<Map>()) Subcommand.fromJson(s)],
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'description': ?description,
    if (inline) 'inline': true,
    'argument': ?argument?.toJson(),
    if (subcommands.isNotEmpty) 'subcommands': [for (final s in subcommands) s.toJson()],
  };

  /// Reads [text], what the user typed after the name. Of the subcommands that start it, the longest wins.
  CommandCall read(String text) {
    final typed = text.trim();
    CommandCall? longest;
    for (final subcommand in subcommands) {
      if (subcommand.name.length <= (longest?.subcommand?.name.length ?? 0)) continue;
      final words = subcommand.name.split(' ').map(RegExp.escape).join(r'\s+');
      final start = RegExp('^$words(?:\\s+|\$)').firstMatch(typed);
      if (start != null) longest = CommandCall(this, subcommand, typed.substring(start.end));
    }
    return longest ?? CommandCall(this, null, typed);
  }
}

/// What [CommandCall.problem] gives, where the command cannot run.
class CommandProblem implements Exception {
  final String message;
  CommandProblem(this.message);
  @override
  String toString() => message;
}

/// A command as the user typed it: the [subcommand], if any, and the [value] of the argument, empty without one.
class CommandCall {
  final Command command;
  final Subcommand? subcommand;
  final String value;
  CommandCall(this.command, this.subcommand, this.value);

  Argument? get argument => subcommand == null ? command.argument : subcommand!.argument;

  /// Whether [problem] needs the choices of [argument].
  bool get needsChoices => argument != null && argument!.hasChoices && (value.isNotEmpty || argument!.required);

  /// Why the command does not accept this, with what it accepts; null when it does. [choices] are those of [argument].
  String? problem(List<Choice> choices) {
    final name = ['/${command.name}', ?subcommand?.name].join(' ');
    final argument = this.argument;
    final values = [for (final choice in choices) choice.value];
    if (value.isEmpty) {
      if (argument == null || !argument.required) return null;
      return '$name needs ${argument.usage}: ${values.isEmpty ? argument.description : _list(values)}';
    }
    if (argument != null && (!argument.hasChoices || values.contains(value))) return null;
    final line = value.split('\n').first;
    final shown = line.length > _longestValue ? '${line.substring(0, _longestValue)}…' : line;
    final usages = [
      if (subcommand == null)
        for (final s in command.subcommands) s.usage,
    ];
    final accepted = argument != null
        ? (values.isEmpty ? 'there is no ${argument.name} now' : 'it accepts: ${_list(values)}')
        : usages.isEmpty
        ? 'it takes no argument'
        : 'it accepts: ${usages.join(', ')}';
    return '$name does not accept "$shown"; $accepted';
  }

  static const _longestValue = 60;
  static const _mostValues = 20;

  static String _list(List<String> values) => [
    ...values.take(_mostValues),
    if (values.length > _mostValues) '… (${values.length - _mostValues} more)',
  ].join(', ');
}

Map<String, Command> _byName(List<Command> commands) => {for (final command in commands) command.name: command};

/// Commands the core runs itself. Extensions cannot register these names.
final coreCommands = _byName(const [
  Command('compact', description: 'Compact the session context now'),
  Command('fork', description: 'Go on in a copy of this session'),
  Command(
    'name',
    description: 'Name the session',
    argument: Argument('text', description: 'The name, such as fix the footer', required: true),
  ),
  Command('new', description: 'Start a new session'),
  Command('reload', description: 'Load the extensions and the .env file again'),
  // Free text: the id of a session that no list shows works too.
  Command(
    'resume',
    description: 'Continue another session of this directory',
    argument: Argument('session', description: 'The id of a session'),
  ),
]);

/// Commands the TUI runs itself. Extensions cannot register these names either. The TUI knows the choices of their
/// arguments.
final clientCommands = _byName(const [
  Command(
    'changelog',
    description: 'Show what changed in each release',
    argument: Argument('extension', description: 'One with a changelog; without it, den', hasChoices: true),
  ),
  Command('context', description: 'Show what the model gets'),
  Command('extensions', description: 'Turn extensions on or off'),
  Command('keys', description: 'Change the key bindings'),
  Command('model', description: 'Switch the model'),
  Command('settings', description: 'Change the options of den and its extensions'),
  Command(
    'theme',
    description: 'Choose the colors',
    argument: Argument('theme', description: 'The name of a theme', hasChoices: true),
  ),
  Command(
    'thinking',
    description: 'Set the thinking level',
    argument: Argument('level', description: 'How much the model reasons', hasChoices: true),
  ),
  Command('tree', description: 'Go to another point of this session'),
  Command('widgets', description: 'Order, show and hide the widgets'),
]);
