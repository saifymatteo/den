import '../lua/host.dart';
import 'control_characters.dart';
import 'extensions.dart';
import 'given.dart' show asList;
import 'images.dart';
import 'session_views.dart';

/// The events that an extension can handle with `den.on`, each with the rule that combines the answers of its
/// handlers. [T] is what the answers combine to; void for an event that takes no answer.
enum Event<T> {
  sessionStart<void>('session_start', _ignore),
  prompt<PromptAnswer>('prompt', _replacePrompt, _promptSoFar),
  beforeTurn<TurnContext>('before_turn', _collect),
  beforeReply<List<Steering>>('before_reply', _collectSteering),
  steer<void>('steer', _ignore),
  toolCall<String?>('tool_call', _firstBlock),
  toolOutput<String>('tool_output', _lastText, _textSoFar),
  deferredTools<List<String>>('deferred_tools', _collectTexts),
  toolResult<Map<String, Object?>>('tool_result', _replaceResult, _resultSoFar),
  beforeCompact<CompactAnswer?>('before_compact', _firstCompaction),
  compact<String>('compact', _lastText),
  branch<void>('branch', _ignore),
  stop<void>('stop', _ignore),
  shutdown<void>('shutdown', _ignore),
  model<void>('model', _ignore),
  meter<void>('meter', _ignore);

  /// The name in `den.on`.
  final String id;

  /// The rule: what [soFar] becomes with the [answer] of a handler of [extension].
  final T Function(T soFar, Object? answer, String extension) combine;

  /// For an event whose answers replace: the fields that show the next handler what the earlier ones made.
  /// Null: each handler gets the same.
  final Map<String, Object?> Function(T soFar)? fieldsSoFar;

  const Event(this.id, this.combine, [this.fieldsSoFar]);
}

/// A prompt after the `prompt` handlers: its text, the notes they added, and the extension that knows it as a
/// message that it received, if any.
typedef PromptAnswer = ({String text, List<String> notes, String? receiver});

/// Text that [extension] gives to the model inside a turn. Clients show it under [label].
typedef Steering = ({String extension, String text, String label});

/// How an extension wants to compact: its own `summary`, and `keep`, the number of the first message that stays,
/// from 1. Null: as den does it. With `postpone`, not before the next reply.
typedef CompactAnswer = ({bool postpone, String? summary, int? keep});

void _ignore(void soFar, Object? answer, String extension) {}

/// Collect: each text and each of the `{parts = {{title, text}, ...}}` joins the system prompt, and each
/// `{message = text}` the messages.
TurnContext _collect(TurnContext soFar, Object? answer, String extension) {
  final message = _messageOf(answer);
  return (
    system: [
      ...soFar.system,
      if (answer is String) (extension: extension, title: null, text: answer),
      if (answer case {'parts': final Object parts}) ..._partsOf(parts, extension),
    ],
    messages: [...soFar.messages, if (message != null) (extension: extension, title: null, text: message)],
  );
}

/// The titled [parts] of a system prompt, without those that have no text. Throws [LuaError] for a wrong one.
List<Contribution> _partsOf(Object parts, String extension) {
  final all = [
    for (final part in asList(parts) ?? (throw _wrongParts))
      switch (part) {
        {'title': final String title, 'text': final String text} => (
          extension: extension,
          title: oneLine(title),
          text: text,
        ),
        _ => throw _wrongParts,
      },
  ];
  return all.where((part) => part.text.trim().isNotEmpty).toList();
}

final _wrongParts = LuaError('parts must be a list of {title, text}');

/// Collect: each `{message = text, label = text}`. Without a label, the user sees the name of the extension.
List<Steering> _collectSteering(List<Steering> soFar, Object? answer, String extension) {
  final message = _messageOf(answer);
  if (message == null) return soFar;
  final label = (answer as Map)['label'];
  final shown = label is String && label.trim().isNotEmpty ? label : extension;
  return [...soFar, (extension: extension, text: message, label: shown)];
}

/// The text of `{message = text}`. A provider refuses a text block without text, so a blank one is null.
String? _messageOf(Object? answer) {
  final message = answer is Map ? answer['message'] : null;
  return message is String && message.trim().isNotEmpty ? message : null;
}

/// Collect: each text.
List<String> _collectTexts(List<String> soFar, Object? answer, String extension) =>
    answer is String ? [...soFar, answer] : soFar;

/// First answer wins: false, or a table with `summary`, `keep` or both.
CompactAnswer? _firstCompaction(CompactAnswer? soFar, Object? answer, String extension) {
  if (soFar != null) return soFar;
  if (answer == false) return (postpone: true, summary: null, keep: null);
  if (answer is! Map) return null;
  final (summary, keep) = (answer['summary'], answer['keep']);
  return (
    postpone: false,
    summary: summary is String && summary.trim().isNotEmpty ? summary : null,
    keep: keep is num ? keep.toInt() : null,
  );
}

/// First block wins: the reason of the first `{block = reason}`. Null: none.
String? _firstBlock(String? soFar, Object? answer, String extension) {
  if (soFar != null || answer is! Map) return soFar;
  final reason = answer['block'];
  return reason == null || reason == false ? null : '$reason';
}

/// Last text wins. With [_textSoFar] it is a replace: the next handler gets the changed text.
String _lastText(String soFar, Object? answer, String extension) => answer is String ? answer : soFar;

Map<String, Object?> _textSoFar(String soFar) => {'text': soFar};

/// Replace: a text, or a table with `text`, and `note` or `received` if given.
PromptAnswer _replacePrompt(PromptAnswer soFar, Object? answer, String extension) {
  if (answer is String) return (text: answer, notes: soFar.notes, receiver: soFar.receiver);
  if (answer is! Map || answer['text'] is! String) return soFar;
  return (
    text: answer['text'] as String,
    notes: [...soFar.notes, if (answer['note'] case final String note) note],
    receiver: answer['received'] == true ? extension : soFar.receiver,
  );
}

Map<String, Object?> _promptSoFar(PromptAnswer soFar) => {'text': soFar.text};

/// Replace: a table is the new result. One that names no images leaves those of the tool.
Map<String, Object?> _replaceResult(Map<String, Object?> soFar, Object? answer, String extension) =>
    answer is Map ? {'id': soFar['id'], 'images': ?soFar['images'], ...toolResult(answer)} : soFar;

Map<String, Object?> _resultSoFar(Map<String, Object?> soFar) => soFar;

/// The result `{content, is_error, images, record}` that [value] stands for, the answer of a tool or of a `tool_result`
/// handler. Only the `record` of a tool counts.
Map<String, Object?> toolResult(Object? value) => switch (value) {
  String text => {'content': text, 'is_error': false},
  Map map => {
    'content': '${map['content'] ?? ''}',
    'is_error': map['is_error'] == true,
    if (imageReferences(map['images']) case final images when images.isNotEmpty) 'images': images,
    if (map['record'] case final Map<Object?, Object?> record) 'record': record,
  },
  _ => {'content': '${value ?? ''}', 'is_error': false},
};

/// Runs [tool] for the call [id] and returns its [toolResult]. An error in the tool is a result too.
Future<Map<String, Object?>> callTool(Tool tool, Object? input, Object? id, Object? parent) async {
  try {
    return toolResult(await tool.run.call([input, id, parent]));
  } on LuaError catch (e) {
    return {'content': e.message, 'is_error': true};
  }
}

/// Calls the handlers of [event] in [registry] one after another, in load order, and combines their answers by the
/// rule of the event, from [start]. A failed handler goes to [onError]; the others still run. One with
/// `block_on_error` stops the tool call then.
///
/// [payload] gives the fields for a handler of an extension, just before it runs. A handler for which [when] is
/// false does not run.
Future<T> runHandlers<T>(
  Registry registry,
  Event<T> event,
  T start, {
  required Map<String, Object?> Function(String extension) payload,
  required void Function(String message) onError,
  bool Function(Handler handler)? when,
}) async {
  var soFar = start;
  for (final handler in registry.handlers[event] ?? const <Handler>[]) {
    if (when != null && !when(handler)) continue;
    final extension = handler.extension.name;
    try {
      final answer = await handler.call([
        {...payload(extension), ...?event.fieldsSoFar?.call(soFar)},
      ]);
      soFar = event.combine(soFar, answer, extension);
    } on LuaError catch (e) {
      onError('$extension: ${event.id} handler failed: $e');
      if (registry.blocksOnError.contains(handler)) {
        final reason = '$extension failed, and its check must run before this call: $e';
        soFar = event.combine(soFar, {'block': reason}, extension);
      }
    }
  }
  return soFar;
}
