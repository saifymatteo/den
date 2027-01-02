import '../lua/host.dart' show HostError;
import 'command_list.dart';
import 'commands.dart';
import 'extension_command.dart';

/// Runs the commands of extensions, and keeps the last list that each one gave: a client can ask for its rows of now,
/// and run its actions.
class CommandLists {
  CommandLists(this._commandOf, this._send);

  /// The command of a name, in the extensions that are loaded now.
  final ExtensionCommand? Function(String name) _commandOf;

  /// Sends a message to the clients.
  final void Function(Map<String, Object?> message) _send;

  /// The last list of each command, and the text after the name that made it.
  final _last = <String, ({String args, CommandList list})>{};

  /// The commands whose list changed since the user ran them.
  final _changed = <String>{};

  /// The work of [sendNow], by command: one after another, so a slow answer never comes after a newer one. A command
  /// that never ends holds only its own list.
  final _sending = <String, Future<void>>{};

  /// Reads [args], what the user typed after the name of [extension]. Throws [CommandProblem] when it does not accept
  /// them.
  Future<CommandCall> check(ExtensionCommand extension, String args) async {
    final call = extension.command.read(args);
    final choices = call.needsChoices ? await extension.choicesOf(call.subcommand?.name) : const <Choice>[];
    if (call.problem(choices) case final problem?) throw CommandProblem(problem);
    return call;
  }

  /// Runs [extension] with [args]. Gives its text, its list or null. Throws as [check].
  Future<Object?> run(ExtensionCommand extension, String args) async {
    final call = await check(extension, args);
    final answer = await extension.execute(call);
    if (answer is CommandList) {
      final name = extension.command.name;
      // Not before: after a wrong list, the clients go on with the one before.
      _last[name]?.list.release();
      _last[name] = (args: args, list: answer);
    }
    return answer;
  }

  /// The user runs the command [name]: what changed before does not count.
  void begin(String name) => _changed.remove(name);

  /// The clients have the list of the command [name] that the user ran. One that had no list yet could not ask again
  /// for a change meanwhile.
  void end(String name) {
    if (_changed.contains(name)) _tellChange(name);
  }

  /// An extension says that the list of its command [name] changed.
  void change(String name) {
    _changed.add(name);
    _tellChange(name);
  }

  void _tellChange(String name) => _send({'type': 'list_changed', 'command': name});

  /// Runs an action of a list at once, also during a turn. Its answer and its error come with the new list.
  Future<void> act(String name, String key, String row) async {
    String? text, problem;
    try {
      final shown = _last[name] ?? (throw HostError('/$name shows no list'));
      text = await shown.list.act(key, row);
    } catch (e) {
      problem = '$e';
    }
    await sendNow(name, text: text, problem: problem);
  }

  /// Runs the command [name] again for the list of now, at once, and sends it with the [text] and the [problem] of an
  /// action. When that fails, the message has no list.
  Future<void> sendNow(String name, {String? text, String? problem}) {
    final before = _sending[name] ?? Future.value();
    return _sending[name] = before.then((_) => _sendList(name, text, problem));
  }

  Future<void> _sendList(String name, String? text, String? problem) async {
    CommandList? list;
    var failure = problem;
    try {
      final args = _last[name]?.args ?? (throw HostError('/$name shows no list'));
      final extension = _commandOf(name) ?? (throw HostError('there is no command /$name any more'));
      final answer = await run(extension, args);
      list = answer is CommandList ? answer : throw HostError('/$name shows no list now');
    } catch (e) {
      failure ??= '$e';
    }
    _send({'type': 'list', 'command': name, 'list': ?list?.json, 'text': ?text, 'problem': ?failure});
  }
}
