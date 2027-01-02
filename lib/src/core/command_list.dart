import '../lua/host.dart' show HostError, LuaExtension;
import 'control_characters.dart';
import 'extensions.dart' show Handler;
import 'given.dart';
import 'widgets.dart' show checkRow;

/// A list that a command returned: rows for the client to draw, and the actions that the user can run on one.
class CommandList {
  /// For the clients: `{title, empty, rows, actions: [{key, label, confirm}]}`. A row is as `checkRow` gives it, with an `id` and
  /// maybe a `group`.
  final Map<String, Object?> json;

  /// The functions of the actions, by key.
  final Map<String, Handler> _actions;

  CommandList._(this.json, this._actions);

  /// Checks what a command of [ext] returned. Throws [HostError], and then frees its functions.
  factory CommandList.from(LuaExtension ext, Object? given) {
    try {
      return CommandList._checked(ext, given);
    } catch (_) {
      ext.release(_functionsIn(ext, given).map((function) => function.id));
      rethrow;
    }
  }

  factory CommandList._checked(LuaExtension ext, Object? given) {
    final fields = fieldsOf('the list', given, const {'actions', 'empty', 'rows', 'title'});
    final rows = [for (final row in listOf('rows', fields['rows'] ?? const [])) _row(row)];
    final ids = <Object?>{};
    for (final row in rows) {
      if (!ids.add(row['id'])) throw HostError('two rows have the id "${row['id']}"');
    }
    final functions = <String, Handler>{};
    Map<String, Object?> actionOf(Object? declared) {
      final action = fieldsOf('an action', declared, const {'confirm', 'key', 'label', 'run'});
      final key = lineOf('an action', 'key', action);
      if (listKeyProblem(key) case final problem?) throw HostError('an action cannot have the key "$key": $problem');
      if (functions.containsKey(key)) throw HostError('two actions have the key $key');
      final run = functionOf(ext, action['run']);
      functions[key] = run ?? (throw HostError('the action $key needs a function run'));
      final confirm = action['confirm'] ?? false;
      if (confirm is! bool) throw HostError('confirm of the action $key must be true or false');
      return {'key': key, 'label': lineOf('an action', 'label', action), if (confirm) 'confirm': true};
    }

    return CommandList._({
      'title': lineOf('the list', 'title', fields),
      if (fields['empty'] != null) 'empty': lineOf('the list', 'empty', fields),
      'rows': _byGroup(rows),
      'actions': [for (final action in listOf('actions', fields['actions'] ?? const [])) actionOf(action)],
    }, functions);
  }

  static Iterable<Handler> _functionsIn(LuaExtension ext, Object? given) {
    if (functionOf(ext, given) case final function?) return [function];
    final parts = switch (given) {
      Map() => given.values,
      List() => given,
      _ => const <Object?>[],
    };
    return parts.expand((part) => _functionsIn(ext, part));
  }

  /// Frees the functions of the actions, when a newer list replaces this one.
  void release() {
    for (final function in _actions.values) {
      function.extension.release([function.id]);
    }
  }

  static Map<String, Object?> _row(Object? given) {
    final row = checkRow(given, more: const {'group', 'id'});
    final fields = given as Map;
    final id = switch (fields['id']) {
      final num number => '$number',
      final String text when text.isNotEmpty => text,
      _ => throw HostError('a row needs an id: a text or a number'),
    };
    return {'id': id, if (fields['group'] != null) 'group': lineOf('a row', 'group', fields), ...row};
  }

  /// [rows] with those of a group together, in the order of the first one of each. Those without a group come first,
  /// because nothing shows where a group ends.
  static List<Map<String, Object?>> _byGroup(List<Map<String, Object?>> rows) {
    final groups = <Object?, List<Map<String, Object?>>>{null: []};
    for (final row in rows) {
      groups.putIfAbsent(row['group'], () => []).add(row);
    }
    return [for (final group in groups.values) ...group];
  }

  /// Runs the action of [key] on the row with the id [row]. Returns the text that it wants to show, or null. Throws
  /// `LuaError` when it fails, and [HostError] when the list has no such action or row.
  Future<String?> act(String key, String row) async {
    final action = _actions[key] ?? (throw HostError('the list has no action $key'));
    if (!(json['rows'] as List).any((r) => (r as Map)['id'] == row)) throw HostError('the row is gone');
    return switch (await action.call([row])) {
      null => null,
      final String text => _printable(text),
      _ => throw HostError('the action $key must return a text or nothing'),
    };
  }

  /// [text] without the colors and the other control characters of a program, which would reach the terminal.
  static String _printable(String text) => plainLines(text.replaceAll(RegExp('\x1b\\[[0-?]*[ -/]*[@-~]'), ''));
}

/// The letters with Ctrl that no action can have. The filter line uses a, c, t and v; a terminal sends h, i, j and m for
/// other keys, and can keep q, s and z for itself. The rest are default keys of den. `d` is free: it exits den only from
/// the empty input, which a list replaces.
const _takenLetters = 'acehijkmopqstuvwz';

/// Why no action of a list can have [key]; null when one can.
String? listKeyProblem(String key) {
  if (key == 'enter') return null;
  if (!RegExp(r'^ctrl\+[a-z]$').hasMatch(key)) return 'use enter, or ctrl+ with a letter: a letter alone filters';
  return _takenLetters.contains(key[key.length - 1]) ? 'den or the terminal uses $key' : null;
}
