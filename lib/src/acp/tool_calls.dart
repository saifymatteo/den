import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/confine.dart';
import '../core/control_characters.dart' show oneLine;
import '../core/images.dart' show imageFile;
import '../tui/format.dart' show skillOf;

/// How long the output of a running call waits for more, so that a loud command does not flood the editor.
const _outputPause = Duration(milliseconds: 200);

/// How much output of a running call the editor gets: each update sends all of it again.
const _maxRunning = 10 * 1024;

/// A larger file shows no diff.
const _maxDiffSource = 1024 * 1024;

/// The tools whose result is code or the output of a program. Other results can be Markdown.
const _codeTools = {'bash', 'read'};

/// The tools that work on the file in `path`.
const _fileTools = {'read', 'edit', 'write'};

/// What the editor shows of the tool calls in one chat.
class ToolCalls {
  /// [cwd] is the absolute working directory of the chat. [dataDir] has the images of tools.
  ToolCalls(String cwd, this._dataDir, this._update) : _cwd = _withoutEnd(_native(cwd));

  /// Without a separator at its end.
  final String _cwd;
  final String _dataDir;
  final void Function(Map<String, Object?> update) _update;

  /// The calls that run, by their id in den.
  final _running = <String, _Call>{};

  /// The ids that the editor knows.
  final _usedIds = <String>{};

  /// den runs the tool [name] with [input]. This reads the file of `write` and `edit` before they change it.
  void start(String id, String name, Object? input) {
    final args = input is Map ? input : const {};
    final path = args['path'];
    final file = path is String && _fileTools.contains(name) ? _pathOf(path) : null;
    final change = file == null ? null : _changeOf(name, args, file);
    final line = name == 'read' && args['offset'] is int ? args['offset'] as int : change?.line;
    final call = _running[id] = _Call(_newId(id), name, change?.diffs ?? const []);
    _update({
      'sessionUpdate': 'tool_call',
      'toolCallId': call.id,
      'title': _titleOf(name, args),
      'kind': switch (name) {
        'read' => 'read',
        'edit' || 'write' => 'edit',
        'bash' => 'execute',
        _ => 'other',
      },
      'status': 'in_progress',
      if (file != null)
        'locations': [
          {'path': file, if (line != null && line > 0) 'line': line},
        ],
      'content': ?change?.diffs,
      'rawInput': input,
    });
  }

  /// The running call [id] gave more output.
  void output(String id, String text) {
    final call = _running[id];
    if (call == null) return;
    call.output = _end(call.output + text);
    if (call.pause != null) {
      call.hasMore = true;
    } else {
      _showOutput(call);
    }
  }

  void _showOutput(_Call call) {
    call.hasMore = false;
    _report(call, content: [...call.diffs, _text(_fenced(call.output))]);
    call.pause = Timer(_outputPause, () {
      call.pause = null;
      if (call.hasMore) _showOutput(call);
    });
  }

  /// The call [id] ended. A diff stays when the call did what it shows.
  void end(String id, String content, {required bool isError, Object? images}) {
    final call = _running.remove(id);
    if (call == null) return;
    call.pause?.cancel();
    _report(
      call,
      status: isError ? 'failed' : 'completed',
      content: call.diffs.isNotEmpty && !isError
          // The editor has them, unless output took their place.
          ? (call.output.isEmpty ? null : call.diffs)
          : [
              if (content.trim().isNotEmpty) _text(_codeTools.contains(call.name) ? _fenced(content) : content),
              if (images is List)
                for (final image in images) ?_image(image as Map),
            ],
    );
  }

  /// The turn is over, for [reason] when it failed. A call without a result, such as after an error of den, does not
  /// run any more.
  void endTurn(String? reason) {
    for (final call in _running.values) {
      call.pause?.cancel();
      _report(call, status: 'failed', content: [if (reason != null) _text(reason)]);
    }
    _running.clear();
  }

  /// Sends nothing any more.
  void close() {
    for (final call in _running.values) {
      call.pause?.cancel();
    }
    _running.clear();
  }

  void _report(_Call call, {String? status, List<Object?>? content}) =>
      _update({'sessionUpdate': 'tool_call_update', 'toolCallId': call.id, 'status': ?status, 'content': ?content});

  /// The id of a new call for the editor. Some models use an id again, and the editor would change the old call.
  String _newId(String id) {
    var unused = id;
    for (var n = 2; !_usedIds.add(unused); n++) {
      unused = '$id-$n';
    }
    return unused;
  }

  String _titleOf(String name, Map<Object?, Object?> args) {
    if (skillOf(name, args) case final skill?) return oneLine('skill $skill');
    final title = switch ((name, args)) {
      ('bash', {'command': final String command}) => command.trim().split('\n').first,
      ('bash', {'job': final int job}) => args['stop'] == true ? 'stop job $job' : 'job $job',
      (_, {'path': final String path}) => '$name ${_shortPath(path)}',
      (_, {'pattern': final String pattern}) => '$name $pattern',
      _ => '',
    };
    return title.isEmpty ? name : oneLine(title);
  }

  /// The absolute path of the file [path], as the system finds it. A path that den cannot resolve stays as it is.
  String _pathOf(String path) {
    final full = resolvePath(path, _cwd);
    try {
      return _native(absoluteFilePath(full));
    } on Exception {
      return _native(full);
    } on ArgumentError {
      return _native(full);
    }
  }

  /// [path] without the working directory.
  String _shortPath(String path) {
    final root = '$_cwd${Platform.pathSeparator}';
    final native = _native(path);
    return native.startsWith(root) ? native.substring(root.length) : path;
  }

  Map<String, Object?>? _image(Map<Object?, Object?> image) {
    try {
      final bytes = imageFile(_dataDir, image['id']! as String).readAsBytesSync();
      return {
        'type': 'content',
        'content': {'type': 'image', 'data': base64.encode(bytes), 'mimeType': image['media_type']},
      };
    } on FileSystemException {
      return null; // The text of the result still names it.
    }
  }
}

/// [path] with the separator of the system. A model on Windows often writes `/`, and an editor compares paths.
String _native(String path) => path.replaceAll('/', Platform.pathSeparator);

String _withoutEnd(String path) {
  final end = Platform.pathSeparator;
  return path.endsWith(end) ? _withoutEnd(path.substring(0, path.length - end.length)) : path;
}

class _Call {
  _Call(this.id, this.name, this.diffs);

  /// The id that the editor knows.
  final String id;
  final String name;

  /// What the call changes, when den can tell.
  final List<Object?> diffs;

  /// The end of the output so far.
  var output = '';

  /// Runs while new output waits.
  Timer? pause;
  var hasMore = false;
}

/// What `edit` or `write` with [args] will change in [file]: the diffs, and the first line of an edit. Null for
/// another tool, or when den cannot tell.
({List<Object?> diffs, int? line})? _changeOf(String name, Map<Object?, Object?> args, String file) {
  Object? diff(String? oldText, String newText) => {
    'type': 'diff',
    'path': file,
    'oldText': oldText,
    'newText': newText,
  };

  switch ((name, args)) {
    case ('write', {'content': final String content}):
      // A link to no file is not new: undoing the call must not delete the link.
      final isNew = FileSystemEntity.typeSync(file, followLinks: false) == FileSystemEntityType.notFound;
      final before = isNew ? null : _textOf(file);
      // Without the old text, an editor takes the file for a new one, and deletes it to undo the call.
      return isNew || before != null ? (diffs: [diff(before, content)], line: null) : null;
    case ('edit', {'edits': final List<Object?> edits}):
      final texts = [
        for (final edit in edits)
          if (edit case {'oldText': final String oldText, 'newText': final String newText}) (oldText, newText),
      ];
      if (texts.isEmpty) return null;
      // As `edit` does: it finds the text with either line end.
      String plain(String text) => text.replaceAll('\r\n', '\n');
      final before = plain(_textOf(file) ?? '');
      final at = before.indexOf(plain(texts.first.$1));
      return (
        diffs: [for (final (oldText, newText) in texts) diff(oldText, newText)],
        line: at < 0 ? null : '\n'.allMatches(before.substring(0, at)).length + 1,
      );
  }
  return null;
}

/// The text of [file]. Null when it is no normal file, is large or has no text.
String? _textOf(String file) {
  try {
    final stat = FileStat.statSync(file);
    if (stat.type != FileSystemEntityType.file || stat.size > _maxDiffSource) return null;
    final bytes = File(file).readAsBytesSync();
    final text = utf8.decode(bytes);
    // `decode` drops the byte order mark, and an undo would lose it.
    final hasMark = bytes.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;
    return hasMark ? '\u{feff}$text' : text;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// The end of [output], from the start of a line if there is one.
String _end(String output) {
  if (output.length <= _maxRunning) return output;
  final end = output.substring(output.length - _maxRunning);
  final line = end.indexOf('\n') + 1;
  if (line > 0 && line < end.length) return end.substring(line);
  // Not from the second half of a character: that is no valid JSON for many editors.
  final isHalf = end.codeUnitAt(0) & 0xfc00 == 0xdc00;
  return isHalf ? end.substring(1) : end;
}

/// [text] as a code block. Its fence is longer than each one in the text.
String _fenced(String text) {
  final longest = RegExp('`+').allMatches(text).fold(2, (most, ticks) => max(most, ticks[0]!.length));
  final fence = '`' * (longest + 1);
  return '$fence\n${text.replaceFirst(RegExp(r'\r?\n$'), '')}\n$fence';
}

Map<String, Object?> _text(String text) => {
  'type': 'content',
  'content': {'type': 'text', 'text': text},
};
