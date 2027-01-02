import '../lua/host.dart' show HostError, LuaExtension;
import 'extensions.dart' show Manifest;
import 'given.dart';

/// What an extension gave to `den.session.open`: the session that it wants, and what to send there first.
class SessionRequest {
  /// The name of the extension.
  final String from;

  /// Null: the model of now.
  final ({String provider, String name})? model;

  /// The thinking level. Null: that of now.
  final String? level;

  /// The id of the session under which `/resume` shows the new one.
  final String? parent;

  /// What the extension gets in `records` of `session_start`.
  final Map<Object?, Object?>? record;

  /// The first prompt, as if the user typed it.
  final String? prompt;

  /// A text of the extension for the model, after [prompt]. Without one it is the first prompt.
  final String? message;

  /// What clients show in place of [message].
  final String? label;

  SessionRequest._(
    this.from, {
    required this.model,
    required this.level,
    required this.parent,
    required this.record,
    required this.prompt,
    required this.message,
    required this.label,
  });

  /// Checks the form of [args]. Throws [HostError]. Whether the model, the level and the parent exist, the core knows.
  factory SessionRequest.from(Manifest manifest, Map<String, Object?> args) {
    fieldsOf('the session', args, const {'label', 'level', 'message', 'model', 'parent', 'prompt', 'record'});
    String? text(String field) => switch (args[field]) {
      null => null,
      final String text when text.trim().isNotEmpty => text,
      _ => throw HostError('$field must be a string with content'),
    };
    final record = args['record'];
    if (record is! Map?) throw HostError('record must be a table with names');
    return SessionRequest._(
      manifest.name,
      model: _modelOf(text('model')),
      level: text('level'),
      parent: text('parent'),
      record: record,
      prompt: text('prompt'),
      message: text('message'),
      label: text('label'),
    );
  }

  /// Whether a turn starts in the new session.
  bool get sends => prompt != null || message != null;

  static ({String provider, String name})? _modelOf(String? model) {
    if (model == null) return null;
    final slash = model.indexOf('/');
    if (slash < 1 || slash == model.length - 1) throw HostError('model must be "<provider>/<model>", not "$model"');
    return (provider: model.substring(0, slash), name: model.substring(slash + 1));
  }
}

/// The time in which a command of [extension] runs, and can open one session.
class SessionOpener {
  final LuaExtension extension;
  SessionOpener(this.extension);

  /// What opened the session; null while there is none.
  SessionRequest? opened;

  /// The running call, without its error. The next work of the core waits for it, also when the command does not.
  Future<void>? running;
}
