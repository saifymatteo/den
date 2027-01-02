import 'dart:async';

import '../lua/host.dart' show HostError;
import 'confine.dart' show resolvePath;
import 'control_characters.dart';
import 'given.dart';
import 'image_file.dart';

/// How a form ended, for the extension: `{action, answers, clarify, closed, reason}`.
typedef FormResult = Map<String, Object?>;

/// Why den closed a form. The extension gets the name as `reason`.
enum FormClose {
  /// The turn that waited for the form was cancelled.
  cancelled,

  /// `/reload`, also that of a change in `/settings` or `/extensions`.
  reload,

  /// The user went to another session, or to another point of this one.
  session,

  /// den closes.
  exit;

  /// What the form gives.
  FormResult get result => {'action': 'cancel', 'closed': true, 'reason': name};
}

/// The forms that wait for an answer of the user (ADR 0039). Each `form` message is followed by one `form_closed`,
/// whatever ended it.
class Forms {
  Forms(this._send, {required String cwd}) : _cwd = cwd;

  /// Sends a message to the clients.
  final void Function(Map<String, Object?> message) _send;

  /// Where the relative path of an image starts.
  final String _cwd;

  final _open = <String, _OpenForm>{};
  var _count = 0;

  /// The open forms, oldest first, for a client that joins.
  List<Map<String, Object?>> get open => [for (final form in _open.values) form.data];

  /// Shows [form], as [checkForm] gives it, and waits for its end. [turn] is the turn that it belongs to, if any.
  Future<FormResult> ask(String extension, Map<String, Object?> form, {Object? turn}) {
    final id = 'form-${++_count}';
    final data = {'id': id, 'from': extension, ...form};
    final result = (_open[id] = _OpenForm(data, turn)).result;
    _send({'type': 'form', ...data});
    return result.future;
  }

  /// Ends the form that the `form_answer` [message] names, and returns the turn that it belongs to. Ignores an answer
  /// to a form that is closed. Throws [HostError] for an answer that does not fit, and the form stays open.
  Object? answer(Map<String, Object?> message) {
    final form = _open[message['id']];
    if (form == null) return null;
    final action = message['action'];
    _end(form, {
      'action': action,
      if (action == 'submit') ...{
        'answers': _answers(form.data, message['answers'] as Map? ?? const {}, _cwd),
        if (message['clarify'] == true) 'clarify': true,
      },
    });
    return form.turn;
  }

  /// Whether [turn] has an open form.
  bool waits(Object? turn) => turn != null && _open.values.any((form) => identical(form.turn, turn));

  /// Closes the forms of [turn], or all of them, for the reason [why].
  void close(FormClose why, {Object? turn}) {
    for (final form in _open.values.toList()) {
      if (turn == null || identical(form.turn, turn)) _end(form, why.result);
    }
  }

  void _end(_OpenForm form, FormResult result) {
    _open.remove(form.data['id']);
    _send({'type': 'form_closed', 'id': form.data['id']});
    form.result.complete(result);
  }
}

class _OpenForm {
  _OpenForm(this.data, this.turn);

  /// The fields of the `form` message.
  final Map<String, Object?> data;
  final Object? turn;
  final result = Completer<FormResult>();
}

/// Checks the form that an extension gave to `den.ui.form` and returns it for the clients: `{title, questions}`, as
/// `protocol.dart` defines them. [fileOf] gives the absolute path of a file that the client may read. Throws [HostError].
Map<String, Object?> checkForm(Object? given, {required String Function(String path) fileOf}) {
  try {
    final form = fieldsOf('the form', given, const {'questions', 'title'});
    final questions = [for (final question in listOf('questions', form['questions'])) _question(question, fileOf)];
    if (questions.isEmpty) throw HostError('the form needs a question');
    _checkUnique('questions have the id', questions.map((q) => q['id']));
    return {'title': ?_line('title', form['title']), 'questions': questions};
  } on HostError catch (e) {
    throw HostError('den.ui.form: ${e.message}');
  }
}

Map<String, Object?> _question(Object? given, String Function(String path) fileOf) {
  final question = fieldsOf('a question', given, const {'id', 'label', 'multiple', 'options', 'prompt'});
  final options = [for (final option in listOf('options', question['options'])) _option(option, fileOf)];
  if (options.isEmpty) throw HostError('a question needs an option');
  _checkUnique('options have the value', options.map((o) => o['value']));
  return {
    'id': _key('a question needs an id', question['id']),
    'label': ?_line('label', question['label']),
    'prompt': _text('prompt', question['prompt']) ?? (throw HostError('a question needs a prompt')),
    if (flagOf('multiple', question)) 'multiple': true,
    'options': options,
  };
}

Map<String, Object?> _option(Object? given, String Function(String path) fileOf) {
  final option = fieldsOf('an option', given, const {'description', 'label', 'preview', 'recommended', 'value'});
  final value = _key('an option needs a value', option['value']);
  return {
    'value': value,
    'label': _line('label', option['label']) ?? oneLine(value),
    'description': ?_text('description', option['description']),
    if (flagOf('recommended', option)) 'recommended': true,
    if (option['preview'] != null) 'preview': _preview(option['preview'], fileOf),
  };
}

/// The text is required: it stands in the place of an image that a client cannot show. An image that is gone is no
/// error, because a form can open again long after its first time: the client says so in place of the image.
Map<String, Object?> _preview(Object? given, String Function(String path) fileOf) {
  final preview = fieldsOf('a preview', given, const {'image', 'text'});
  final text = preview['text'];
  if (text is! String?) throw HostError('text of a preview must be a text');
  // The spaces before the first line belong to a drawing.
  final drawing = plainLines(text ?? '').replaceFirst(RegExp(r'^([ \t]*\n)+'), '').trimRight();
  if (drawing.isEmpty) throw HostError('a preview needs a text');
  return {
    'text': drawing,
    if (preview['image'] != null) 'image': fileOf(_key('image must be a path', preview['image'])),
  };
}

void _checkUnique(String what, Iterable<Object?> keys) {
  final seen = <Object?>{};
  for (final key in keys) {
    if (!seen.add(key)) throw HostError('two $what "$key"');
  }
}

/// A text that comes back as it is, such as an id.
String _key(String problem, Object? value) =>
    value is String && value.isNotEmpty ? value : throw HostError('$problem: a text');

/// [value] for one line; null for none and for a blank one.
String? _line(String name, Object? value) => switch (_text(name, value)) {
  null => null,
  final text => oneLine(text),
};

/// [value] with its lines; null for none and for a blank one. A model wrote it, so den cleans it and does not refuse it.
String? _text(String name, Object? value) {
  if (value is! String?) throw HostError('$name must be a text');
  final text = plainLines(value ?? '').trim();
  return text.isEmpty ? null : text;
}

/// The [given] answers of the client to [form], by the id of the question, without those that say nothing.
Map<String, Object?> _answers(Map<String, Object?> form, Map<Object?, Object?> given, String cwd) {
  final questions = {for (final q in (form['questions'] as List).cast<Map<String, Object?>>()) q['id']: q};
  final answers = <String, Object?>{};
  for (final MapEntry(key: id, value: answer as Map) in given.entries) {
    final question = questions[id];
    if (question == null) throw HostError('answers.$id: the form has no such question');
    Map<String, Object?>? words(Object? given) {
      try {
        return _words(given, cwd);
      } on HostError catch (e) {
        throw HostError('answers.$id: ${e.message}');
      }
    }

    final known = {for (final option in question['options'] as List) (option as Map)['value']};
    final values = {...?answer['values'] as List?};
    final notes = {
      for (final MapEntry(key: value, value: note) in (answer['option_notes'] as Map? ?? const {}).entries)
        value: ?words(note),
    };
    for (final value in [...values, ...notes.keys]) {
      if (!known.contains(value)) throw HostError('answers.$id: the question has no option "$value"');
    }
    if (values.length > 1 && question['multiple'] != true) throw HostError('answers.$id: choose one option');
    final (own, note) = (words(answer['own']), words(answer['note']));
    if (values.isEmpty && own == null && note == null && notes.isEmpty) continue;
    answers['$id'] = {
      'values': values.toList(),
      'own': ?own,
      'note': ?note,
      if (notes.isNotEmpty) 'option_notes': notes,
    };
  }
  return answers;
}

/// What the user wrote, `{text, images}`; null when it has neither. Throws [HostError] for a path that is no image, so
/// the user can correct the answer.
Map<String, Object?>? _words(Object? given, String cwd) {
  if (given is! Map) return null;
  final text = given['text'] as String? ?? '';
  final images = [
    for (final image in (given['images'] as List? ?? const []).cast<Map<Object?, Object?>>())
      {'path': image['path'] as String, 'mark': ?image['mark']},
  ];
  for (final {'path': path as String} in images) {
    try {
      checkImage(resolvePath(path, cwd));
    } on ImageProblem catch (e) {
      throw HostError('cannot take the image $path: $e; remove it or add it again');
    }
  }
  if (text.trim().isEmpty && images.isEmpty) return null;
  return {if (text.trim().isNotEmpty) 'text': text, if (images.isNotEmpty) 'images': images};
}
