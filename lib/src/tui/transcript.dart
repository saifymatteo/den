import 'dart:math' show Random;

import 'package:nocterm/nocterm.dart' show Component;

import '../core/session_views.dart' show isRequest;
import 'format.dart';
import 'glow_rule.dart' show workTexts, workWords;
import 'status.dart' show tilde;

/// A rendered part of a block, kept until its key changes. Nocterm skips a component that is the same object, so
/// new output does not parse or color every old block again.
class KeptView {
  Component? _view;
  Object? _key;

  /// The view for [key], which holds all that [render] reads.
  Component of(Object key, Component Function() render) {
    if (_view case final view? when _key == key) return view;
    _key = key;
    return _view = render();
  }
}

/// One part of the transcript, from top to bottom.
sealed class Block {}

class Note extends Block {
  Note(this.text, this.color, {this.endedTurn = false});
  final String text;

  /// The name of a color, as extensions give it.
  final String color;

  /// Whether it is the error that ended a turn: then it belongs to the conversation.
  final bool endedTurn;
}

/// The result of a command: a hint for the user, no part of the conversation.
class Hint extends Block {
  Hint(this.command, this.text);
  final String command;
  final String text;
}

/// Release notes: a [title] and markdown.
class Changelog extends Block {
  Changelog(this.title, this.text);
  final String title;
  final String text;
}

/// A block that shows its text only while it is [open]. A click or Ctrl+O flips it.
abstract interface class Foldable {
  abstract bool open;
}

/// A message of an extension to the model: a skill, the end of a background
/// job, the report of a subagent. Closed, it shows only its [title].
class Extra extends Block implements Foldable {
  Extra(this.title, this.text, {required this.open});
  final String title;
  final String text;
  final view = KeptView();

  /// What shows under the [title] while it is open: the [text] without the title at its start. Empty when there is no
  /// more.
  late final String body = _withoutTitle();

  /// What goes with the title: punctuation or a dash, then blank space. The indent of a later line stays.
  static final _titleEnd = RegExp(r'(?:[.,:;!?…]+|[ \t]+[-–—](?=\s))?(?:(?:[ \t]*\r?\n)+|[ \t]+|$)');

  String _withoutTitle() {
    if (!text.startsWith(title)) return text;
    // Without one, the title is only a part of a word, such as `job 1` of `job 10`.
    final end = _titleEnd.matchAsPrefix(text, title.length);
    return end == null ? text : text.substring(end.end);
  }

  @override
  bool open;
}

/// The names of one kind, by the place that they come from; null when it is not known.
typedef LoadedKind = ({String kind, Map<String?, List<String>> places});

/// What den loaded, at the start of a new session and after `/reload`. Closed, it has one line for each kind; open,
/// also where each name comes from.
class Loaded extends Block implements Foldable {
  Loaded(this.version, this.kinds, {required this.open});

  /// The version of den; null for one that is not packaged.
  final String? version;
  final List<LoadedKind> kinds;

  @override
  bool open;
}

/// A prompt the user sent. A command does not show, only its result, as in pi.
class Prompt extends Block {
  Prompt(this.text);
  final String text;
}

/// The local time at the end of a turn and how long the turn took. A turn
/// adds one only while [Transcript.stamps] is on.
class Stamp extends Block {
  Stamp(this.at, this.took);
  final DateTime at;
  final Duration took;
}

class Reply extends Block {
  final text = StringBuffer();
  final view = KeptView();
}

/// Thinking text. Closed, it shows as one `Thinking...` line, as in pi.
class Thinking extends Block implements Foldable {
  Thinking({required this.open});
  final text = StringBuffer();

  @override
  bool open;
}

/// An image file that an extension shows.
class ShownImage extends Block {
  ShownImage(this.path, {required this.text, required this.size});
  final String path;

  /// What the image shows, or the path again.
  final String text;

  /// The pixels at the time of the call. The file can change later.
  final (int width, int height) size;
}

/// A compaction: what it did, and the summary that the model now has instead.
class Compaction extends Block implements Foldable {
  Compaction(this.data, {required this.open});

  /// The `compact` message, or the data of the entry.
  final Map<String, Object?> data;

  @override
  bool open;
}

/// A compaction that runs. Its [Compaction] takes its place.
class Compacting extends Block {}

/// Lines of the output of a running tool that show while it is closed.
const shortResultLines = 4;

/// Tool calls in a row, with no other block between them. Two or more normal calls have a group line, which opens
/// into one row per call. Calls at [ToolCall.isTopLevel] always show.
class ToolGroup extends Block implements Foldable {
  ToolGroup({required this.open});

  final tools = <ToolCall>[];

  /// The calls that the group line counts.
  Iterable<ToolCall> get normal => tools.where((t) => !t.isTopLevel);

  /// Whether the group has a line that counts its calls. For a lone call it would say the same thing twice.
  bool get hasLine => normal.length > 1;

  /// The calls that stand under the line of the open group, in call order.
  Iterable<ToolCall> get indented => hasLine && open ? normal : const [];

  /// The calls that stand at the left edge, in the order of their rows. Under the line of an open group that is call
  /// order; else those that run come last.
  List<ToolCall> get atEdge {
    if (hasLine && open) return tools.where((t) => t.isTopLevel).toList();
    final calls = tools.where((t) => t.isTopLevel || t.isUrgent || !hasLine);
    return [...calls.where((t) => t.result != null), ...calls.where((t) => t.result == null)];
  }

  /// Whether a click on the group line changes something: an open group closes, and a closed one opens when it hides a
  /// call.
  bool get folds => hasLine && (open || normal.any((t) => !t.isUrgent));

  @override
  bool open;
}

class ToolCall implements Foldable {
  ToolCall(this.name, this.input, {required this.facts, required this.isInner, bool expanded = false})
    : _open = expanded ? true : null;
  final String name;
  final Object? input;

  /// How the calls of the loaded tools show now: that can change after this call came.
  final ToolFacts Function() facts;

  /// Whether another tool made the call.
  final bool isInner;

  /// The name of the skill that the call reads; null for any other call.
  late final skill = skillOf(name, input);

  /// Whether the call always shows at the left edge of its group, and the group line does not count it: the read of a
  /// skill, or a call of a top-level tool. An inner call belongs to its caller.
  bool get isTopLevel => !isInner && (skill != null || facts().isTopLevel(name));

  /// The calls that the tool made itself, in order.
  final inner = <ToolCall>[];

  /// Partial output while the tool runs; the result replaces it.
  final output = StringBuffer();
  String? result;
  bool isError = false;

  /// The shown lines of the output.
  final view = KeptView();

  /// The lines of the result, or of the output so far, without the blank ones at the end. Those of an error have none at
  /// the start either, because its first line must say what went wrong; in other output they can be a part of a file.
  List<String> get lines => result == null ? _split('$output') : _resultLines;

  /// Kept, because each frame asks for them.
  late final _resultLines = isError
      ? _split(result!).skipWhile((line) => line.trim().isEmpty).toList()
      : _split(result!);

  static List<String> _split(String text) => text.trim().isEmpty ? const [] : text.trimRight().split('\n');

  /// How many of [lines] show while the call is closed: the first ones while it runs, the first one of an error.
  int get closedLines => result == null ? shortResultLines : (isError ? 1 : 0);

  /// Whether it runs or failed.
  bool get isUrgent => result == null || isError;

  /// Those of [inner] that show while the call is closed. After its end none does: its result says what counts.
  Iterable<ToolCall> get closedInner => result == null ? inner.where((t) => t.isUrgent) : const [];

  /// Whether the call hides lines or inner calls while it is closed.
  bool get folds => lines.length > closedLines || closedInner.length < inner.length;

  /// Opens or closes the call with its inner calls.
  void openAll(bool open) {
    this.open = open;
    for (final tool in inner) {
      tool.openAll(open);
    }
  }

  /// What the user chose with a click or Ctrl+O; null before that.
  bool? _open;

  @override
  bool get open => _open ?? (result != null && isTopLevel && facts().startsOpen(name));

  @override
  set open(bool open) => _open = open;
}

/// A prompt or a command that the user sent and the core did not take yet.
class _Sent {
  _Sent(this.text, {this.command, this.block});
  final String text;

  /// The name of a command; null for a prompt.
  final String? command;

  /// Its block when the transcript has it already; else it shows above the input.
  Prompt? block;

  /// Whether the command runs now, and the rule above the input says so.
  bool runs = false;
}

/// How a turn ended. [failed] is also true for a cancelled one.
typedef TurnEnd = ({DateTime at, Duration took, bool failed});

/// What the conversation shows: its [blocks], what waits for the core, and
/// whether work runs. It follows the messages of the core and draws nothing.
class Transcript {
  Transcript({this.version, this.home, this.now = DateTime.now});

  /// The version of den, for [Loaded].
  final String? version;

  /// The home directory, which [Loaded] shows as `~`.
  final String? home;

  /// The clock.
  final DateTime Function() now;

  final blocks = <Block>[];

  /// How the calls of the loaded tools show. It can change after a call came, so a call is drawn with those of now.
  ToolFacts get toolFacts => _toolFacts;
  ToolFacts _toolFacts = const ToolFacts.none();

  /// The calls without a result, by id.
  final _tools = <Object?, ToolCall>{};

  /// What the core did not take yet, oldest first.
  final _sent = <_Sent>[];

  /// Whether a turn runs.
  bool get busy => _busy;
  bool _busy = false;

  /// Whether the prompt of the running turn arrived.
  bool _begun = false;

  /// Whether the user cancelled the running turn.
  bool _cancelled = false;

  /// When the running turn started; null when no turn runs.
  DateTime? get turnStart => _turnStart;
  DateTime? _turnStart;

  /// The place in [workWords] of the word that the running or the next turn starts with. It changes after each turn.
  int get firstWord => _firstWord;
  int _firstWord = _anyWord();

  static int _anyWord() => Random().nextInt(workWords.length);

  /// The last turn since the session opened here.
  TurnEnd? get lastTurn => _lastTurn;
  TurnEnd? _lastTurn;

  /// The text for what the core does now, such as a compaction; null for nothing.
  String? get work => workTexts[_work];

  /// The `kind` of the last `work` message.
  Object? _work;

  /// The [blocks], and at their end the compaction that runs.
  List<Block> get shown => [...blocks, if (_work == 'compact') Compacting()];

  /// Whether each turn ends with a [Stamp].
  bool stamps = true;

  /// Whether new blocks start open.
  bool _expanded = false;

  /// Whether new thinking blocks start open.
  bool _thinkingOpen = false;

  /// Starts the transcript of the session in [info] (a `session` message):
  /// clears the old one, then shows what loaded for a new session, the warnings, and the entries of a resumed log.
  void start(Map<String, Object?> info) {
    blocks.clear();
    _toolFacts = ToolFacts(info['tools']);
    for (final sent in _sent) {
      sent.block = null;
    }
    _tools.clear();
    _expanded = _thinkingOpen = false;
    _lastTurn = null;
    // A session that goes on has its conversation to show.
    if (info['transcript'] == null) _showLoaded(info['loaded']);
    for (final warning in (info['warnings'] as List?) ?? const []) {
      note('warning: $warning', 'warning');
    }
    for (final entry in (info['transcript'] as List?) ?? const []) {
      _replay((entry as Map).cast<String, Object?>());
    }
    // A call with no result in the log does not run any more.
    for (final tool in _tools.values) {
      tool
        ..result = 'interrupted'
        ..isError = true;
    }
    _tools.clear();
  }

  /// Shows [loaded] of a `session` or `loaded` message, in place of what loaded before. Null: shows nothing.
  void _showLoaded(Object? loaded) {
    blocks.removeWhere((block) => block is Loaded);
    if (loaded is! List) return;
    final kinds = <LoadedKind>[];
    for (final {'kind': kind, 'items': items} in loaded.cast<Map<Object?, Object?>>()) {
      final places = <String?, List<String>>{};
      for (final item in (items as List).cast<Map<Object?, Object?>>()) {
        final from = item['from'] as String?;
        places.putIfAbsent(from == null ? null : tilde(from, home), () => []).add('${item['name']}');
      }
      kinds.add((kind: '$kind', places: places));
    }
    blocks.add(Loaded(version, kinds, open: _expanded));
  }

  /// Leaves only the conversation, as pi does after a reload.
  void _dropResults() => blocks.removeWhere(
    (block) => switch (block) {
      Hint() || Changelog() => true,
      Note(:final endedTurn) => !endedTurn,
      _ => false,
    },
  );

  void note(String text, String color) => blocks.add(Note(text, color));

  /// Shows the result [text] of [command]. It replaces the hint right before it, as in pi; the list of another
  /// command stays.
  void hint(String command, String text) {
    if (blocks.lastOrNull case Hint last when last.command == command || !last.text.contains('\n')) {
      blocks.removeLast();
    }
    blocks.add(Hint(command, text.trimRight()));
  }

  /// Whether the core cannot take a new prompt or command at once.
  bool get _waits => _busy || _work != null || _sent.isNotEmpty;

  /// The user sent the prompt [text].
  void sentPrompt(String text) {
    final block = _waits ? null : Prompt(text);
    _sent.add(_Sent(text, block: block));
    if (block == null) return;
    blocks.add(block);
    _busy = true;
    _turnStart = now();
  }

  /// The user sent the command [name] as [text].
  void sentCommand(String text, String name) {
    if (_waits) _sent.add(_Sent(text, command: name));
  }

  /// Whether a prompt waits that the user can take back.
  bool get canTakeBack => _sent.any((s) => s.command == null && s.block == null);

  /// The core gave the newest waiting prompt back.
  void _takenBack() {
    final prompt = _sent.where((s) => s.command == null).lastOrNull;
    if (prompt == null) return;
    _sent.remove(prompt);
    if (prompt.block == null) return;
    // It waited for something that does not show, such as a command that runs.
    blocks.remove(prompt.block);
    if (_begun) return;
    _busy = false;
    _turnStart = null;
  }

  /// The prompts and commands that wait. A prompt joins the running turn after
  /// this step: the reply that streams, with its tool calls. A command waits
  /// for the end of the turn, and what follows it too.
  List<({String text, bool afterTurn})> get queue {
    final waiting = _sent.where((s) => s.block == null && !s.runs).toList();
    final command = waiting.indexWhere((s) => s.command != null);
    return [for (final (i, sent) in waiting.indexed) (text: sent.text, afterTurn: command >= 0 && i >= command)];
  }

  void receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'prompt':
        final received = m['received'] == true;
        if (m['from'] == null || received) _taken(received: received);
        _addExtra(m);
        if (m['steered'] == true) return;
        _begun = _busy = true;
        _turnStart = now();
      case 'taken_back':
        if (m['text'] != null) _takenBack();
      case 'text_delta':
        if (blocks.lastOrNull is! Reply) blocks.add(Reply());
        (blocks.last as Reply).text.write(m['text']);
      case 'thinking_delta':
        if (blocks.lastOrNull is! Thinking) blocks.add(Thinking(open: _thinkingOpen));
        (blocks.last as Thinking).text.write(m['text']);
      case 'tool_call':
        final parent = _tools[m['parent']];
        final tool = ToolCall(
          '${m['name']}',
          m['input'],
          facts: () => _toolFacts,
          isInner: parent != null,
          expanded: _expanded,
        );
        _tools[m['id']] = tool;
        if (parent != null) {
          parent.inner.add(tool);
          return;
        }
        if (blocks.lastOrNull is! ToolGroup) blocks.add(ToolGroup(open: _expanded));
        final group = blocks.last as ToolGroup;
        // The user can read the output of a lone call: the line of the group that comes now must not hide it.
        if (group.normal.singleOrNull case final lone?) group.open = lone.open;
        group.tools.add(tool);
      case 'tool_output':
        _tools[m['id']]?.output.write(m['text']);
      case 'tool_result':
        final tool = _tools.remove(m['id']);
        if (tool == null) return;
        tool
          ..result = '${m['content'] ?? ''}'
          ..isError = m['is_error'] == true;
      case 'shown_image':
        final size = (m['width'] as int, m['height'] as int);
        blocks.add(ShownImage('${m['path']}', text: '${m['text']}', size: size));
      case 'error':
        // The core sends it right before the `turn_end`, which can have a part of the reply.
        if (_busy && m['message'] == 'cancelled') _cancelled = true;
        blocks.add(Note('error: ${m['message']}', 'bad', endedTurn: m['ends_turn'] == true));
      case 'tools':
        _toolFacts = ToolFacts(m['tools']);
      case 'reload':
        _dropResults();
      case 'loaded':
        _showLoaded(m['loaded']);
      case 'compact':
        // Its `work` message without a kind comes later, and the two must not show together.
        _work = null;
        blocks.add(Compaction(m, open: _expanded));
      case 'work':
        final kind = m['kind'];
        _work = kind;
        // Inside a turn, den does it by itself.
        if (kind == null || _busy) return;
        if (_sent.firstOrNull case final next? when next.command == kind) next.runs = true;
      case 'command_end':
        final name = '${m['name']}';
        final command = _sent.where((s) => s.command == name).firstOrNull;
        if (command != null) _sent.remove(command);
        if (m['text'] case final String text when text.isNotEmpty) hint(name, text);
      case 'turn_end':
        // Without a provider the core takes the prompt with no `prompt` message.
        if (!_begun) _taken();
        // A turn that failed has no text.
        final failed = _cancelled || m['text'] == null;
        _begun = _busy = _cancelled = false;
        final start = _turnStart;
        _turnStart = null;
        _firstWord = _anyWord();
        if (start == null) return;
        final end = now();
        final took = end.difference(start);
        _lastTurn = (at: end, took: took, failed: failed);
        if (stamps) blocks.add(Stamp(end, took));
    }
  }

  /// Shows one entry of a resumed log as the live messages showed it.
  void _replay(Map<String, Object?> entry) {
    final data = (entry['data'] as Map?)?.cast<String, Object?>() ?? {};
    switch (entry['type']) {
      case 'user':
        if (data['from'] == null) blocks.add(Prompt('${data['label'] ?? data['text']}'));
        _addExtra(data);
      case 'message':
        _addExtra({...data, 'from': data['extension']});
      case 'assistant':
        if (data['thinking'] case final String thinking) receive({'type': 'thinking_delta', 'text': thinking});
        if (data['text'] case final String text when text.isNotEmpty) receive({'type': 'text_delta', 'text': text});
      case 'branch':
        if (data['summary'] case final String summary) {
          blocks.add(Extra('summary of the branch you left', summary, open: _expanded));
        }
      // Any other error was of a command or a handler, or is in a log from before the mark.
      case 'error' when data['ends_turn'] != true:
        return;
      case 'tool_call' || 'tool_result' || 'shown_image' || 'error' || 'compact':
        receive({...data, 'type': entry['type']});
      case 'inner_call':
        receive({...data, 'type': 'tool_call'});
      case 'inner_result':
        receive({...data, 'type': 'tool_result'});
    }
  }

  /// Shows what extensions put into the prompt [m], a `prompt` message or the
  /// data of a `user` entry.
  void _addExtra(Map<String, Object?> m) {
    final (text, label) = ('${m['text']}', m['label'] as String?);
    final notes = (m['notes'] as List?)?.join(', ');
    final typed = isRequest(m);
    if (typed) blocks.add(Prompt('${m['request']}'));
    if (m['from'] == null || typed) {
      if (notes == null) return;
      final added = label != null && text.startsWith(label) ? text.substring(label.length) : text;
      return blocks.add(Extra(notes, added.trim(), open: _expanded));
    }
    blocks.add(Extra(notes ?? label ?? '${m['from']}', text, open: _expanded));
    if (m['request'] case final String request) blocks.add(Prompt(request));
  }

  /// The core took the oldest prompt of [_sent]: it moves to the transcript.
  /// With [received] it was no prompt of the user, so it leaves the transcript.
  void _taken({bool received = false}) {
    final prompt = _sent.where((s) => s.command == null).firstOrNull;
    if (prompt == null) return;
    _sent.remove(prompt);
    if (received) {
      blocks.remove(prompt.block);
    } else if (prompt.block == null) {
      blocks.add(Prompt(prompt.text));
    }
  }

  /// Opens or closes all thinking text, also what comes later.
  void toggleThinking() => _showThinking(!_thinkingOpen);

  void _showThinking(bool open) {
    _thinkingOpen = open;
    for (final thinking in blocks.whereType<Thinking>()) {
      thinking.open = open;
    }
  }

  /// Opens or closes thinking text, texts of extensions, compaction summaries and every tool group and call.
  void toggleAll() {
    _expanded = !_expanded;
    _showThinking(_expanded);
    for (final block in blocks) {
      if (block case final Foldable foldable) foldable.open = _expanded;
      if (block is ToolGroup) {
        for (final tool in block.tools) {
          tool.openAll(_expanded);
        }
      }
    }
  }
}
