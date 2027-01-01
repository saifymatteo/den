/// A command that the user runs as `/name`: one of the core, of the TUI or of an extension. Clients get it in the
/// `commands` message.
class Command {
  final String name;

  /// One line for the popup of `/`.
  final String? description;

  /// Whether the popup also offers it inside a prompt, not only at its start.
  final bool inline;

  const Command(this.name, {this.description, this.inline = false});

  factory Command.fromJson(Map<Object?, Object?> json) =>
      Command('${json['name']}', description: json['description'] as String?, inline: json['inline'] == true);

  Map<String, Object?> toJson() => {'name': name, 'description': ?description, if (inline) 'inline': true};
}

Map<String, Command> _byName(List<Command> commands) => {for (final command in commands) command.name: command};

/// Commands the core runs itself. Extensions cannot register these names.
final coreCommands = _byName(const [
  Command('compact', description: 'Compact the session context now'),
  Command('fork', description: 'Go on in a copy of this session'),
  Command('name', description: '<text> — Name the session'),
  Command('new', description: 'Start a new session'),
  Command('reload', description: 'Load the extensions and the .env file again'),
  Command('resume', description: 'Continue another session of this directory'),
]);

/// Commands the TUI runs itself. Extensions cannot register these names either.
final clientCommands = _byName(const [
  Command('changelog', description: '[extension] — Show what changed in each release'),
  Command('context', description: 'Show what the model gets'),
  Command('extensions', description: 'Turn extensions on or off'),
  Command('keys', description: 'Change the key bindings'),
  Command('model', description: 'Switch the model'),
  Command('settings', description: 'Change the options of den and its extensions'),
  Command('theme', description: 'Choose the colors'),
  Command('thinking', description: 'Set the thinking level'),
  Command('tree', description: 'Go to another point of this session'),
  Command('widgets', description: 'Order, show and hide the widgets'),
]);
