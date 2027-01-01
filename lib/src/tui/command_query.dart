import '../core/commands.dart';

/// A row of the popup. [text] goes into the input in place of what the popup matches: a path, or the whole command up
/// to there. [needsMore]: the command cannot run without what follows. [isValue]: it ends the command.
typedef PopupRow = ({String label, String? detail, String text, bool needsMore, bool isValue});

/// The command that the user types after its name, such as `/mcp on d`: what fits there.
class CommandQuery {
  CommandQuery._(this._call, this._typed);

  /// Reads [text], which starts with `/`. Null while the name has no space after it, and for an unknown command.
  static CommandQuery? read(String text, List<Command> commands) {
    final match = RegExp(r'^/(\S+)\s+([\s\S]*)$').firstMatch(text);
    final command = commands.where((c) => c.name == match?[1]).firstOrNull;
    return command == null ? null : CommandQuery._(command.read(match![2]!), match[2]!);
  }

  final CommandCall _call;

  /// All that follows the name of the command.
  final String _typed;

  /// Whether a new word starts at the cursor.
  bool get _atWord => _typed.isEmpty || _typed.trimRight() != _typed;

  /// The argument at the cursor; null while the user types a subcommand.
  Argument? get _argument => _call.subcommand == null || _atWord || _call.value.isNotEmpty ? _call.argument : null;

  /// The command and the subcommand whose choices the popup needs; null when it needs none.
  (String, String?)? get choicesOf =>
      _argument?.hasChoices == true ? (_call.command.name, _call.subcommand?.name) : null;

  /// Free text that the user can type now, before its first letter.
  Argument? get freeText => _call.value.isEmpty && _argument?.hasChoices == false ? _argument : null;

  /// Whether the command can run as it stands, with no word begun.
  bool get isComplete => _atWord && _call.value.isEmpty && _call.argument?.required != true;

  /// The subcommands that fit, then the [choices] that do.
  List<PopupRow> rows(List<Choice> choices) {
    final (command, subcommand) = (_call.command, _call.subcommand);
    final start = ['/${command.name}', ?subcommand?.name].join(' ');
    return [
      for (final s in matching(command.subcommands, _typed.replaceAll(RegExp(r'\s+'), ' '), (s) => s.name))
        (
          label: s.usage,
          detail: s.description,
          text: '/${command.name} ${s.name}',
          needsMore: s.argument?.required == true,
          isValue: false,
        ),
      if (_argument != null)
        for (final c in matching(
          choices,
          '${_call.value}${_atWord && _call.value.isNotEmpty ? ' ' : ''}',
          (c) => c.value,
        ))
          (label: c.value, detail: c.description, text: '$start ${c.value}', needsMore: false, isValue: true),
    ];
  }
}

/// The [items] whose name has [typed] in it: the same name first, then those that start with it.
List<T> matching<T>(Iterable<T> items, String typed, String Function(T item) nameOf) {
  final wanted = typed.toLowerCase();
  final ranks = [<T>[], <T>[], <T>[]];
  for (final item in items) {
    final name = nameOf(item).toLowerCase();
    if (!name.contains(wanted)) continue;
    ranks[name == wanted ? 0 : (name.startsWith(wanted) ? 1 : 2)].add(item);
  }
  return [for (final rank in ranks) ...rank];
}
