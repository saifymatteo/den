import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';

import 'copy_area.dart';
import 'copy_cell.dart';
import 'keymap.dart';
import 'markdown.dart';
import '../core/extensions.dart' show clientCommands;
import '../core/settings.dart' show Option, lastUsed;
import '../core/widgets.dart' show WidgetPlace, widgetPlaces, widgetPlacesJson;
import 'picker.dart';
import 'prompt_history.dart';
import 'spinner.dart';
import 'tree.dart';
import 'widgets.dart';

/// Lines of the output of a running tool shown before they are cut.
const shortResultLines = 4;

/// The terminal client. It knows the core only through the client protocol:
/// it reads [messages], writes with [send], and starts from [info] (the
/// `session` message).
///
/// Keys: Enter sends, Shift+Enter or Ctrl+J adds a line, Esc cancels the
/// turn, Ctrl+C copies the selected input text, else clears the input, and a
/// second Ctrl+C in a row quits,
/// Ctrl+D on an empty input quits, Ctrl+O opens or closes thinking text and
/// all tool groups and calls, Ctrl+T only thinking text, Shift+Tab sets the next thinking level,
/// Ctrl+P shows or hides the widgets ([WidgetList], [SummaryRow]), PageUp/PageDown scroll, Ctrl+End jumps to the newest text, Up on the top line of the input shows the
/// previous prompt of [history] and Down on the bottom line the next one,
/// then the draft. A click on a group line or a call line opens or
/// closes it; a drag or a double click on any text copies it ([CopyArea]).
/// A `/` opens a popup of the commands, inside a text one of the skills: Up and Down move the mark,
/// Tab completes, Enter runs, Esc closes. `/resume` opens a [Picker] of the sessions to continue;
/// `/model` opens one of the models of every provider, `/thinking` one of the thinking levels, `/extensions` one to turn extensions on or off,
/// `/settings` one of the options, `/context` one of all that the model gets, `/tree` one of the entries of all branches,
/// `/widgets` one to order, show and hide the widgets, `/keys` one of the key bindings ([Keymap]); the keys above are the defaults.
class DenTui extends StatefulComponent {
  const DenTui({
    super.key,
    required this.messages,
    required this.send,
    required this.info,
    this.onQuit,
    this.history,
    this.keymap,
    this.home,
  });

  final Stream<Map<String, Object?>> messages;
  final void Function(Map<String, Object?> message) send;
  final Map<String, Object?> info;

  /// Called on the second Ctrl+C in a row, or on Ctrl+D when the input is
  /// empty. Default: [shutdownApp].
  final void Function()? onQuit;

  /// The prompts of the working directory. Default: a history in memory.
  final PromptHistory? history;

  /// The keys of the user. Default: the default keys.
  final Keymap? keymap;

  /// The home directory, which the header shows as `~`; null shows full paths.
  final String? home;

  @override
  State<DenTui> createState() => _DenTuiState();
}

/// An option in `/settings`: the extension that has it, and its saved value.
typedef _Setting = ({String owner, Option option, Object? value});

/// A command the popup can complete. An [inline] one also works inside a prompt.
typedef _Command = ({String name, String? description, bool inline});

sealed class _Block {}

class _Note extends _Block {
  _Note(this.text, this.color);
  final String text;
  final Color color;
}

/// The result of a command: a hint for the user, no part of the conversation.
class _Hint extends _Block {
  _Hint(this.command, this.text);
  final String command;
  final String text;
}

/// Text that an extension gave to the model: a skill, the end of a background
/// job, the report of a subagent. Closed, it shows only its [title].
class _Extra extends _Block {
  _Extra(this.title, this.text, {required this.open});
  final String title;
  final String text;

  /// Whether the text shows. A click or Ctrl+O flips it.
  bool open;
}

/// A prompt or a command that the user sent and the core did not take yet.
class _Sent {
  _Sent(this.text, {this.command, this.block});
  final String text;

  /// The name of a command; null for a prompt.
  final String? command;

  /// Its block when the transcript has it already; else it shows above the input.
  _Prompt? block;
}

/// A prompt the user sent. A command does not show, only its result, as in pi.
class _Prompt extends _Block {
  _Prompt(this.text);
  final String text;
}

/// The local time at the end of a turn and how long the turn took. A turn
/// adds one only while a `reply` style has `time`.
class _Stamp extends _Block {
  _Stamp(this.at, this.took);
  final DateTime at;
  final Duration took;
}

class _Reply extends _Block {
  final text = StringBuffer();

  /// The rendered text, kept until the text or the style changes. Nocterm
  /// skips a component that is the same object, so new output does not parse
  /// the markdown of every old reply again.
  Component? _view;
  int _length = 0;
  Object? _style;

  Component view(Object style, Component Function(String text) render) {
    if (_view case final view? when _length == text.length && identical(_style, style)) return view;
    _length = text.length;
    _style = style;
    return _view = render('$text');
  }
}

/// Thinking text. Closed, it shows as one `Thinking...` line, as in pi.
class _Thinking extends _Block {
  _Thinking({required this.open});
  final text = StringBuffer();

  /// Whether the text shows. A click or Ctrl+O flips it.
  bool open;
}

/// A compaction: what it did, and the summary that the model now has instead.
class _Compaction extends _Block {
  _Compaction(this.data, {required this.open});

  /// The `compact` message, or the data of the log entry, which has only the summary.
  final Map<String, Object?> data;

  /// Whether the summary shows. A click or Ctrl+O flips it.
  bool open;
}

class _Tool {
  _Tool(this.name, this.input);
  final String name;
  final Object? input;

  /// Partial output while the tool runs; the result replaces it.
  final output = StringBuffer();
  String? result;
  bool isError = false;

  /// Whether the full output shows. A click on the call line flips it.
  bool open = false;
}

/// Tool calls in a row, with no text between them: one line that opens into
/// one line per call.
class _ToolGroup extends _Block {
  _ToolGroup({required this.open});
  final tools = <_Tool>[];

  /// Whether the call lines show. A click on the group line flips it.
  bool open;
}

class _DenTuiState extends State<DenTui> {
  final _blocks = <_Block>[];
  final _tools = <Object?, _Tool>{};
  final _input = TextEditingController();
  final _scroll = AutoScrollController();
  late final StreamSubscription<Map<String, Object?>> _sub;

  /// Whether the transcript follows new output: true at its end, false after
  /// a scroll up.
  bool _following = true;

  /// Status items by id: text and position (`left`, `right` or `bar`).
  final _status = <String, ({String text, String position, Color? color})>{};
  Map<String, Object?>? _meter;

  /// The widgets of extensions by `<extension>/<id>`, and the order and visibility that the user chose.
  final _widgets = <String, Map<String, Object?>>{};
  List<WidgetPlace> _places = const [];

  /// The widgets of which only the title shows.
  final _folded = <String>{};

  /// Whether the sidebar shows on a wide screen, and the panel on a narrow one.
  bool _sidebar = true;
  bool _panel = false;

  /// Whether the last layout had room for the sidebar.
  bool _wide = false;

  /// The look sections of `den.ui.style`, from each `session` and `style` message.
  Map<String, Map<String, Object?>> _style = const {};

  /// When the running turn started; null when no turn runs.
  DateTime? _turnStart;
  late Map<String, Object?> _session;
  String? _name;
  bool _busy = false;

  /// The user quit, and den still closes.
  bool _quitting = false;

  /// What the core did not take yet, oldest first.
  final _sent = <_Sent>[];

  /// Whether the prompt of the running turn arrived.
  bool _begun = false;

  /// What a slow command does, for the spinner; null when none runs.
  String? _progress;
  bool _expanded = false;

  /// Whether new thinking blocks start open.
  bool _thinkingOpen = false;

  /// The key that each action of an extension has in the core, such as `alt+v`.
  Map<String, String> _extensionKeys = const {};

  late final _keymap = component.keymap ?? Keymap.memory();

  /// Runs while the `Copied` label shows.
  Timer? _copied;

  /// The last key was Ctrl+C: a second one in a row exits.
  bool _ctrlC = false;

  /// The current model, from each `session` and `model` message.
  late Map<String, Object?> _model;

  /// The open [Picker] or [LineInput], which takes the keys; null when none shows.
  Component? _picker;

  /// A text that shows in place of the transcript, as lines; null shows the transcript.
  List<String>? _page;
  final _pageScroll = ScrollController();

  /// Runs once the next `commands` message came.
  void Function()? _onCommands;

  /// Gets the next `models` message in place of `/model`.
  void Function(List<Object?> models)? _onModels;

  /// The `/command` before the cursor that the completion popup matches; null while it is closed.
  String? _query;

  /// The commands of the last `commands` message, and [clientCommands].
  List<_Command> _commands = const [];

  /// The marked row of the popup.
  int _marked = 0;

  /// Tab was pressed before the `commands` answer came; the answer completes.
  bool _tabDue = false;

  /// The input text of the last change, to tell an edit from a cursor move.
  String _lastText = '';

  /// The input changed in this key press. Nocterm reports the new text with the
  /// cursor at its end, then once more when it puts the cursor in its place.
  bool _cursorDue = false;

  late final _history = component.history ?? PromptHistory.memory();

  /// The index in [_history] that the input shows; null while it shows the
  /// draft, which [_draft] keeps during browsing.
  int? _shown;
  String _draft = '';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.isAutoScrollEnabled == _following) return;
      setState(() => _following = _scroll.isAutoScrollEnabled);
    });
    _showSession(component.info);
    _showKeyProblems();
    _sub = component.messages.listen((m) => setState(() => _receive(m)));
  }

  /// Starts the transcript of the session in [info] (a `session` message):
  /// clears the old one and its tool groups (closed again), then shows the
  /// warnings. The header and the footer read [info] too.
  void _showSession(Map<String, Object?> info) {
    _session = info;
    _scroll.scrollToBottom();
    _blocks.clear();
    for (final sent in _sent) {
      sent.block = null;
    }
    _tools.clear();
    _expanded = _thinkingOpen = false;
    final positions = (info['status_positions'] as Map?) ?? {};
    final colors = (info['status_colors'] as Map?) ?? {};
    _status
      ..clear()
      ..addAll({
        for (final MapEntry(:key, :value) in ((info['status'] as Map?) ?? {}).entries)
          '$key': (text: '$value', position: '${positions[key] ?? 'left'}', color: _hex(colors[key])),
      });
    _meter = (info['meter'] as Map?)?.cast<String, Object?>();
    _widgets
      ..clear()
      ..addAll({
        for (final MapEntry(:key, :value) in ((info['widgets'] as Map?) ?? {}).entries)
          '$key': (value as Map).cast<String, Object?>(),
      });
    _places = widgetPlaces(info['widget_places']);
    _setStyle(info['style']);
    _setKeys(info['keys']);
    _name = info['name'] as String?;
    _model = {
      for (final key in ['provider', 'model', 'level']) key: info[key],
    };
    for (final warning in (info['warnings'] as List?) ?? const []) {
      _blocks.add(_Note('warning: $warning', Colors.yellow));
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

  /// Shows one entry of a resumed log as the live messages showed it.
  void _replay(Map<String, Object?> entry) {
    final data = (entry['data'] as Map?)?.cast<String, Object?>() ?? {};
    switch (entry['type']) {
      case 'user':
        if (data['from'] == null) _blocks.add(_Prompt('${data['label'] ?? data['text']}'));
        _addExtra(data);
      case 'assistant':
        if (data['thinking'] case final String thinking) _receive({'type': 'thinking_delta', 'text': thinking});
        if (data['text'] case final String text when text.isNotEmpty) _receive({'type': 'text_delta', 'text': text});
      case 'branch':
        if (data['summary'] case final String summary) {
          _blocks.add(_Extra('summary of the branch you left', summary, open: _expanded));
        }
      case 'tool_call' || 'tool_result' || 'error' || 'compact':
        _receive({...data, 'type': entry['type']});
    }
  }

  /// Shows what extensions put into the prompt [m], a `prompt` message or the
  /// data of a `user` entry.
  void _addExtra(Map<String, Object?> m) {
    final (text, label) = ('${m['text']}', m['label'] as String?);
    final notes = (m['notes'] as List?)?.join(', ');
    if (m['from'] == null) {
      if (notes == null) return;
      final added = label != null && text.startsWith(label) ? text.substring(label.length) : text;
      return _blocks.add(_Extra(notes, added.trim(), open: _expanded));
    }
    _blocks.add(_Extra(notes ?? label ?? '${m['from']}', text, open: _expanded));
    if (m['request'] case final String request) _blocks.add(_Prompt(request));
  }

  /// The core took the oldest prompt of [_sent]: it moves to the transcript.
  /// With [received] it was no prompt of the user, so it leaves the transcript.
  void _taken({bool received = false}) {
    final prompt = _sent.where((s) => s.command == null).firstOrNull;
    if (prompt == null) return;
    _sent.remove(prompt);
    if (received) {
      _blocks.remove(prompt.block);
    } else if (prompt.block == null) {
      _blocks.add(_Prompt(prompt.text));
    }
  }

  /// Opens the picker of the sessions in a `sessions` message.
  void _pickSession(List<Object?> sessions) {
    if (sessions.isEmpty) return _blocks.add(_Note('no other session in this directory', Colors.grey));
    String time(Object? ts) => DateTime.tryParse('$ts')?.toLocal().toString().substring(0, 16) ?? '';
    _picker = Picker(
      title: 'resume a session',
      items: [for (final s in sessions.cast<Map>()) (id: '${s['id']}', label: '${s['label']}', detail: time(s['ts']))],
      onSelect: (id) {
        setState(() => _picker = null);
        component.send({'type': 'command', 'name': 'resume', 'args': id});
      },
      onClose: () => setState(() => _picker = null),
    );
  }

  /// Opens the picker of the models in a `models` message, as `provider/model`.
  /// A selection switches from the next turn.
  void _pickModel(List<Object?> models) {
    String label(Map m) => m['model'] == null ? '${m['provider']}' : '${m['provider']}/${m['model']}';
    final byId = {for (final m in models.cast<Map>()) label(m): m};
    _picker = Picker(
      title: 'switch the model',
      items: [
        for (final MapEntry(key: id, value: m) in byId.entries)
          if ([?m['name'] as String?, if (m['context_window'] case final int w) '$w tokens'] case final detail)
            (id: id, label: id, detail: detail.isEmpty ? null : detail.join(' · ')),
      ],
      onSelect: (id) {
        setState(() => _picker = null);
        component.send({'type': 'model', 'provider': byId[id]!['provider'], 'model': byId[id]!['model']});
      },
      onClose: () => setState(() => _picker = null),
    );
  }

  /// The thinking levels, in the order of the `session` message.
  List<String> get _levels => [for (final level in _session['levels'] as List? ?? const []) '$level'];

  void _setLevel(String level) => component.send({'type': 'level', 'level': level});

  /// Opens the picker of the thinking levels, on the current one.
  void _pickLevel() {
    _picker = Picker(
      title: 'thinking level',
      initial: '${_model['level']}',
      items: [for (final level in _levels) (id: level, label: level, detail: null)],
      onSelect: (level) {
        setState(() => _picker = null);
        _setLevel(level);
      },
      onClose: () => setState(() => _picker = null),
    );
  }

  /// Opens the picker of the extensions in an `extensions` message. Enter
  /// turns the marked one on or off; Esc saves the changes in one reload,
  /// because each reload ends the background jobs.
  void _pickExtensions(List<Object?> extensions, [Map<String, bool> changes = const {}]) {
    final all = extensions.cast<Map>();
    final byName = {for (final e in all) '${e['name']}': e};
    bool on(Map e) => changes[e['name']] ?? e['enabled'] == true;
    // The description comes last: a narrow screen cuts the end.
    String detail(Map e) => [
      if (on(e) && e['problem'] != null) '${e['problem']}',
      if (e['flag'] != null) 'set by ${e['flag']}',
      ?e['description'],
      if (e['origin'] != 'bundled') '${e['origin']}',
    ].join(' · ');
    final longestName = byName.keys.fold(0, (longest, name) => max(longest, name.length));
    _picker = Picker(
      title: 'extensions',
      keys: 'enter turns on or off · esc saves',
      labelWidth: '[x] '.length + longestName,
      items: [
        for (final e in all) (id: '${e['name']}', label: '${on(e) ? '[x]' : '[ ]'} ${e['name']}', detail: detail(e)),
      ],
      onSelect: (id) {
        final extension = byName[id]!;
        if (extension['flag'] != null) return;
        final next = {...changes, id: !on(extension)};
        if (next[id] == extension['enabled']) next.remove(id);
        setState(() => _pickExtensions(extensions, next));
      },
      onClose: () {
        setState(() {
          _picker = null;
          if (changes.isNotEmpty) _progress = _slowCommands['reload'];
        });
        if (changes.isNotEmpty) component.send({'type': 'extensions', 'set': changes});
      },
    );
  }

  /// Opens the picker of the widgets. Enter shows or hides the marked one, Alt+Up and Alt+Down move it; the
  /// screen follows at once, and Esc saves.
  void _pickWidget(List<WidgetPlace> places) {
    if (places.isEmpty) return _blocks.add(_Note('no extension has a widget', Colors.grey));
    void change(List<WidgetPlace> next) => setState(() {
      _places = next;
      _pickWidget(next);
    });
    String title(String id) => '${_widgets[id]?['title'] ?? id}';
    String detail(String id) => [
      id.split('/').first,
      if (_widgets[id] == null)
        'its extension is off'
      else if ((_widgets[id]!['rows'] as List).isEmpty)
        'nothing to show now',
    ].join(' · ');
    final longest = places.fold(0, (longest, place) => max(longest, title(place.id).length));
    _picker = Picker(
      title: 'widgets',
      keys: 'enter shows or hides · alt+↑↓ moves · esc saves',
      labelWidth: '[x] '.length + longest,
      items: [
        for (final place in places)
          (id: place.id, label: '${place.visible ? '[x]' : '[ ]'} ${title(place.id)}', detail: detail(place.id)),
      ],
      onSelect: (id) =>
          change([for (final place in places) place.id == id ? (id: id, visible: !place.visible) : place]),
      onMove: (id, step) {
        final at = places.indexWhere((place) => place.id == id);
        change(
          [...places]
            ..removeAt(at)
            ..insert(at + step, places[at]),
        );
      },
      onClose: () {
        setState(() => _picker = null);
        component.send({'type': 'widgets', 'set': widgetPlacesJson(places)});
      },
    );
  }

  /// Opens the picker of the parts in a `context` message. Enter shows the
  /// text of the marked one in place of the transcript.
  void _showContext(Map<String, Object?> m) {
    final parts = (m['parts'] as List).cast<Map>();
    final meter = m['meter'] as Map;
    final all = parts.fold<int>(0, (sum, p) => sum + (p['tokens'] as int));
    final longest = parts.fold<int>(0, (longest, p) => max(longest, '${p['title']}'.length));
    _picker = Picker(
      title: [
        'context',
        if (m['sent'] == true)
          '${formatTokens(meter['used'] as int)} of ${formatTokens(meter['limit'] as int)} tokens, the parts are estimates'
        else
          'before the first turn; extensions such as memory can add more',
      ].join(' · '),
      keys: 'enter shows · esc closes',
      labelWidth: longest,
      items: [
        for (final (i, p) in parts.indexed)
          (
            id: '$i',
            label: '${p['title']}',
            detail:
                '${formatTokens(p['tokens'] as int).padLeft(5)}  '
                '${(100 * (p['tokens'] as int) / max(1, all)).round().toString().padLeft(3)}%',
          ),
      ],
      onSelect: (id) => setState(() {
        final part = parts[int.parse(id)];
        _page = ['${part['title']}', '', ...'${part['text']}'.split('\n')];
        _pageScroll.jumpTo(0);
      }),
      onKey: (event) {
        switch (event.logicalKey) {
          case LogicalKey.pageUp:
            _pageScroll.pageUp();
          case LogicalKey.pageDown:
            _pageScroll.pageDown();
          default:
            return false;
        }
        return true;
      },
      onClose: () => setState(() => _picker = _page = null),
    );
  }

  /// The text of a node of the `tree` message: what it is, then its first line.
  static String _entryText(Map<Object?, Object?> node) {
    final text = '${node['text']}'.split('\n').first;
    return switch (node['kind']) {
      'prompt' => '> $text',
      'tool' => '${node['tool']} ${callArgument('${node['tool']}', _decoded(text))}',
      'compact' => 'compacted: $text',
      'branch' => 'summary of a branch: $text',
      'note' => '▸ $text',
      _ => text,
    };
  }

  /// The JSON value [text], or [text] itself when it was cut.
  static Object? _decoded(String text) {
    try {
      return jsonDecode(text);
    } on FormatException {
      return text;
    }
  }

  /// Opens the picker of the entries of all branches. Enter on a prompt goes
  /// before it and puts its text into the input; on another entry it goes on after it.
  void _pickEntry(List<TreeNode> nodes, String? leaf, {TreeFilter filter = TreeFilter.noTools, String? marked}) {
    final (:rows, :here) = treeRows(nodes, leaf, filter);
    if (nodes.isEmpty) return _blocks.add(_Note('the session has no entries yet', Colors.grey));
    _picker = Picker(
      key: ValueKey('tree ${filter.name} $marked'),
      title: 'tree · ${filter.label} (ctrl+o changes)',
      keys: 'enter goes there · esc closes',
      labelWidth: 0,
      initial: marked ?? here,
      items: [
        for (final (node, prefix) in rows)
          (id: node.id, label: '$prefix${node.text}', detail: node.id == here ? '← here' : null),
      ],
      onKey: (event) {
        if (!event.matches(LogicalKey.keyO, ctrl: true)) return false;
        final next = TreeFilter.values[(filter.index + 1) % TreeFilter.values.length];
        setState(() => _pickEntry(nodes, leaf, filter: next));
        return true;
      },
      onSelect: (id) {
        if (id == leaf && nodes.any((n) => n.id == id && n.kind != 'prompt')) return setState(() => _picker = null);
        setState(
          () => _picker = Picker(
            key: const ValueKey('summary'),
            title: 'the branch you leave stays in the tree',
            keys: 'enter goes there · esc goes back',
            items: const [
              (id: 'no', label: 'Go there', detail: null),
              (id: 'yes', label: 'Go there, and give the model a summary of what I leave', detail: null),
            ],
            onSelect: (answer) {
              setState(() {
                _picker = null;
                if (answer == 'yes') _progress = 'Summarizing the branch';
              });
              component.send({'type': 'tree', 'go': id, 'summarize': answer == 'yes'});
            },
            onClose: () => setState(() => _pickEntry(nodes, leaf, filter: filter, marked: id)),
          ),
        );
      },
      onClose: () => setState(() => _picker = null),
    );
  }

  /// Opens the picker of the options. With [marked], a position in [settings], it shows the
  /// options of the same owner and starts on that one; else one row for each owner, and typing
  /// finds the options of all. Enter changes an option: it flips a `bool`, and opens a list or a
  /// line for the others. Esc goes back to the owners, and from there saves the [changes] (by
  /// position) at once, because an option of an extension needs a reload. [from]: the owner to start on.
  void _pickSetting(List<_Setting> settings, {Map<int, Object?> changes = const {}, int? marked, String? from}) {
    Object? now(int i) => changes.containsKey(i) ? changes[i] : settings[i].value;
    String shown(Object? value) => switch (value) {
      true => 'on',
      false => 'off',
      '' => '(not set)',
      _ => '$value',
    };
    void open(int i, [Map<int, Object?>? next]) =>
        setState(() => _pickSetting(settings, changes: next ?? changes, marked: i));
    void change(int i, Object? value) =>
        open(i, value == settings[i].value ? ({...changes}..remove(i)) : {...changes, i: value});
    void choose(int i, List<PickerItem> items) => setState(
      () => _picker = Picker(
        key: const ValueKey('choice'),
        title: settings[i].option.label,
        keys: 'enter takes it · esc goes back',
        initial: '${now(i)}',
        items: items,
        onSelect: (id) => change(i, id),
        onClose: () => open(i),
      ),
    );

    PickerItem row(int i, String label) {
      final option = settings[i].option;
      final value = option.type != 'secret'
          ? shown(now(i))
          : now(i) == true || now(i) is String && now(i) != ''
          ? 'set'
          : 'not set';
      return (id: '$i', label: label, detail: [value, ?option.description].join(' · '));
    }

    final owner = marked == null ? null : settings[marked].owner;
    // The positions of the options by owner.
    final groups = <String, List<int>>{};
    for (final (i, s) in settings.indexed) {
      groups.putIfAbsent(s.owner, () => []).add(i);
    }
    // The space keeps the id of a group apart from a position.
    String groupId(String owner) => 'group $owner';
    final items = owner != null
        ? [for (final i in groups[owner]!) row(i, settings[i].option.label)]
        : [
            for (final MapEntry(:key, :value) in groups.entries)
              (id: groupId(key), label: key, detail: value.length == 1 ? '1 option' : '${value.length} options'),
          ];
    final deeper = [
      if (owner == null)
        for (final (i, s) in settings.indexed) row(i, '${s.owner} · ${s.option.label}'),
    ];
    _picker = Picker(
      key: ValueKey('settings $owner'),
      title: ['settings', ?owner].join(' · '),
      keys: owner == null ? 'enter opens · esc saves' : 'enter changes · esc goes back',
      labelWidth: items.fold<int>(0, (longest, item) => max(longest, item.label.length)),
      initial: marked != null ? '$marked' : groupId(from ?? ''),
      items: items,
      deeper: deeper,
      onSelect: (id) {
        final group = groups.entries.where((g) => groupId(g.key) == id).firstOrNull;
        if (group != null) return open(group.value.first);
        final i = int.parse(id);
        final option = settings[i].option;
        switch (option.type) {
          case 'bool':
            change(i, now(i) != true);
          case 'choice':
            choose(i, [for (final c in option.choices) (id: c, label: c, detail: null)]);
          case 'model':
            _onModels = (models) => choose(i, [
              (id: lastUsed, label: lastUsed, detail: null),
              for (final m in models.cast<Map>())
                if (m['model'] != null)
                  (id: '${m['provider']}/${m['model']}', label: '${m['provider']}/${m['model']}', detail: null),
            ]);
            component.send({'type': 'models'});
          default:
            final number = option.type == 'number';
            final secret = option.type == 'secret';
            Object? parse(String text) => number ? int.tryParse(text) : text;
            setState(
              () => _picker = LineInput(
                title: [option.label, if (secret) 'empty removes it', ?option.description].join(' · '),
                text: secret ? '' : '${now(i)}',
                hidden: secret,
                check: (text) => option.accepts(parse(text))
                    ? null
                    : 'a whole number${option.min == null ? '' : ' from ${option.min}'}'
                          '${option.max == null ? '' : ' to ${option.max}'}, please',
                onSubmit: (text) => change(i, parse(text)),
                onClose: () => open(i),
              ),
            );
        }
      },
      onClose: () {
        _onModels = null;
        if (owner != null) return setState(() => _pickSetting(settings, changes: changes, from: owner));
        setState(() {
          _picker = null;
          if (changes.keys.any((i) => settings[i].owner != 'den')) _progress = _slowCommands['reload'];
        });
        if (changes.isEmpty) return;
        component.send({
          'type': 'settings',
          'set': [
            for (final MapEntry(key: i, :value) in changes.entries)
              {'extension': settings[i].owner, 'key': settings[i].option.key, 'value': value},
          ],
        });
      },
    );
  }

  @override
  void dispose() {
    _sub.cancel();
    _copied?.cancel();
    _input.dispose();
    _scroll.dispose();
    _pageScroll.dispose();
    super.dispose();
  }

  void _receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'session':
        _showSession(m);
        // A prompt to edit, after `/tree`; a draft of the user stays.
        if (m['draft'] case final String draft when _input.text.trim().isEmpty) _setInput(draft);
      case 'sessions':
        _pickSession(m['sessions'] as List? ?? const []);
      case 'models':
        final show = _onModels ?? _pickModel;
        _onModels = null;
        show(m['models'] as List? ?? const []);
      case 'extensions':
        _pickExtensions(m['extensions'] as List? ?? const []);
      case 'tree':
        _pickEntry([
          for (final n in (m['nodes'] as List).cast<Map>())
            (id: '${n['id']}', parent: n['parent'] as String?, kind: '${n['kind']}', text: _entryText(n)),
        ], m['leaf'] as String?);
      case 'context':
        _showContext(m);
      case 'settings':
        _pickSetting([
          for (final s in (m['settings'] as List? ?? const []).cast<Map>())
            (owner: '${s['extension']}', option: Option.fromJson('${s['key']}', s), value: s['value']),
        ]);
      case 'commands':
        _commands = [
          for (final MapEntry(:key, :value) in clientCommands.entries) (name: key, description: value, inline: false),
          for (final c in (m['commands'] as List? ?? const []).cast<Map>())
            (name: '${c['name']}', description: c['description'] as String?, inline: c['inline'] == true),
        ]..sort((a, b) => a.name.compareTo(b.name));
        if (_tabDue && _matches.isNotEmpty) _complete(_matches.first);
        _tabDue = false;
        final show = _onCommands;
        _onCommands = null;
        show?.call();
      case 'prompt':
        final received = m['received'] == true;
        if (m['from'] == null || received) _taken(received: received);
        _addExtra(m);
        if (m['steered'] == true) return;
        _begun = _busy = true;
        _turnStart = DateTime.now();
      case 'text_delta':
        if (_blocks.lastOrNull is! _Reply) _blocks.add(_Reply());
        (_blocks.last as _Reply).text.write(m['text']);
      case 'thinking_delta':
        if (_blocks.lastOrNull is! _Thinking) _blocks.add(_Thinking(open: _thinkingOpen));
        (_blocks.last as _Thinking).text.write(m['text']);
      case 'tool_call':
        final tool = _Tool('${m['name']}', m['input'])..open = _expanded;
        _tools[m['id']] = tool;
        if (_blocks.lastOrNull is! _ToolGroup) _blocks.add(_ToolGroup(open: _expanded));
        (_blocks.last as _ToolGroup).tools.add(tool);
      case 'tool_output':
        _tools[m['id']]?.output.write(m['text']);
      case 'tool_result':
        final tool = _tools.remove(m['id']);
        if (tool == null) return;
        tool
          ..result = '${m['content'] ?? ''}'
          ..isError = m['is_error'] == true;
      case 'meter':
        _meter = m;
      case 'model':
        _model = {..._model, ...m}..remove('type');
      case 'name':
        _name = m['name'] as String?;
      case 'keys':
        // After `/reload`, which reads the file of the user again too.
        _keymap.load();
        _setKeys(m['keys']);
        _showKeyProblems();
      case 'insert':
        _insert('${m['text']}');
      case 'style':
        _setStyle(m['style']);
      case 'status':
        final (id, text) = ('${m['id']}', m['text'] as String?);
        text == null
            ? _status.remove(id)
            : _status[id] = (text: text, position: '${m['position'] ?? 'left'}', color: _hex(m['color']));
      case 'widget':
        final widget = (m['widget'] as Map?)?.cast<String, Object?>();
        widget == null ? _widgets.remove(m['id']) : _widgets['${m['id']}'] = widget;
      case 'widget_places':
        _places = widgetPlaces(m['places']);
      case 'error':
        _blocks.add(_Note('error: ${m['message']}', Colors.red));
      case 'compact':
        _blocks.add(_Compaction(m, open: _expanded));
      case 'command_end':
        _progress = null;
        final name = '${m['name']}';
        final command = _sent.where((s) => s.command == name).firstOrNull;
        if (command != null) _sent.remove(command);
        if (m['text'] case final String text when text.isNotEmpty) {
          // A hint replaces the one right before it, as in pi; the list of another command stays.
          if (_blocks.lastOrNull case _Hint last when last.command == name || !last.text.contains('\n')) {
            _blocks.removeLast();
          }
          _blocks.add(_Hint(name, text));
        }
      case 'turn_end':
        // Without a provider the core takes the prompt with no `prompt` message.
        if (!_begun) _taken();
        // A cancelled turn already reported `error: cancelled`.
        _begun = _busy = false;
        final start = _turnStart;
        _turnStart = null;
        if (start != null && _style['reply']?['time'] == true) {
          _blocks.add(_Stamp(DateTime.now(), DateTime.now().difference(start)));
        }
    }
  }

  void _setKeys(Object? keys) {
    final all = [for (final k in (keys as List?) ?? const []) (k as Map).cast<String, Object?>()];
    _extensionKeys = {for (final k in all) '${k['action']}': '${k['key']}'};
    _keymap.extensions = [
      for (final k in all) (id: '${k['action']}', description: '${k['description']}', keys: ['${k['key']}']),
    ];
  }

  void _showKeyProblems() {
    final unknown = _keymap.unknown;
    for (final problem in [
      ..._keymap.problems,
      if (unknown.isNotEmpty) 'keybindings.json: den has no action ${unknown.join(', ')}',
    ]) {
      _blocks.add(_Note('warning: $problem', Colors.yellow));
    }
  }

  void _setStyle(Object? style) => _style = {
    for (final MapEntry(:key, :value) in ((style as Map?) ?? const {}).entries)
      '$key': (value as Map).cast<String, Object?>(),
  };

  /// The color of [field] in the style [section], or null when unset.
  Color? _color(String section, String field) => _hex(_style[section]?[field]);

  /// A `#rrggbb` color, or null.
  static Color? _hex(Object? hex) => hex is String ? Color(int.parse(hex.substring(1), radix: 16)) : null;

  /// The commands that take a while, with the text of the spinner.
  static const _slowCommands = {'compact': 'Compacting the context', 'reload': 'Reloading the extensions'};

  /// Whether the core cannot take a new prompt or command at once.
  bool get _waits => _busy || _progress != null || _sent.isNotEmpty;

  void _submit(String line) {
    final text = line.trim();
    if (text.isEmpty) return;
    _setInput('');
    _shown = null;
    _history.add(text);
    _run(text);
  }

  /// Sends the prompt or runs the `/command` in [text]; the input stays.
  void _run(String text) {
    // The reply shows also after a scroll up.
    _scroll.scrollToBottom();
    setState(() {
      if (text == '/resume') {
        component.send({'type': 'sessions'});
      } else if (text == '/model') {
        component.send({'type': 'models'});
      } else if (text == '/thinking') {
        _pickLevel();
      } else if (text.startsWith('/thinking ')) {
        _setLevel(text.substring('/thinking '.length).trim());
      } else if (text == '/extensions') {
        component.send({'type': 'extensions'});
      } else if (text == '/keys') {
        _onCommands = _pickKey;
        component.send({'type': 'commands'});
      } else if (text == '/tree') {
        component.send({'type': 'tree'});
      } else if (text == '/context') {
        component.send({'type': 'context'});
      } else if (text == '/settings') {
        component.send({'type': 'settings'});
      } else if (text == '/widgets') {
        _pickWidget(allPlaces(_widgets, _places));
      } else if (text.startsWith('/')) {
        final space = text.indexOf(' ');
        final name = space < 0 ? text.substring(1) : text.substring(1, space);
        final args = space < 0 ? '' : text.substring(space + 1).trim();
        if (_waits) {
          _sent.add(_Sent(text, command: name));
        } else {
          _progress = _slowCommands[name];
        }
        component.send({'type': 'command', 'name': name, 'args': args});
      } else {
        final waits = _waits;
        final block = waits ? null : _Prompt(text);
        _sent.add(_Sent(text, block: block));
        if (block != null) {
          _blocks.add(block);
          _busy = true;
          _turnStart = DateTime.now();
        }
        component.send({'type': 'prompt', 'text': text});
      }
    });
  }

  /// Called on each change of the input. An edit that leaves the cursor at the
  /// end of a `/command` name opens the popup, as in pi; any other closes it.
  void _onEdit(String text) {
    if (text == _lastText && !_cursorDue) return;
    _cursorDue = text != _lastText;
    _lastText = text;
    final typed = _typedCommand;
    if (_query == null && typed == null) return;
    setState(() => typed == null ? _query = null : _openPopup(typed));
  }

  /// The text of the input before the cursor.
  String get _beforeCursor => _input.text.substring(0, _input.selection.extentOffset);

  /// The word before the cursor when it starts with `/`, else null.
  String? get _typedCommand => RegExp(r'(?:^|\s)(/\S*)$').firstMatch(_beforeCursor)?[1];

  /// Whether [_query] starts the input, where every command works. Later in
  /// the text only the inline ones do.
  bool get _queryLeads => _beforeCursor.trimLeft() == _query;

  void _openPopup(String typed) {
    if (_query == null) component.send({'type': 'commands'});
    _query = typed;
    _marked = 0;
  }

  /// Puts [command] in place of the `/` word at the cursor; the other text stays.
  void _complete(_Command command) {
    final (text, cursor) = (_input.text, _input.selection.extentOffset);
    final start = cursor - _query!.length;
    final rest = text.substring(cursor).replaceFirst(RegExp(r'^\S+'), '');
    final head = '${text.substring(0, start)}/${command.name} ';
    _setInput(head + (rest.startsWith(' ') ? rest.substring(1) : rest));
    _input.selection = TextSelection.collapsed(offset: head.length);
  }

  /// Replaces the input from code, which closes the popup.
  void _setInput(String text) {
    _lastText = text;
    _query = null;
    _input.text = text;
  }

  /// The commands that match [_query]: first the names that start with it,
  /// then those that contain it.
  List<_Command> get _matches {
    final typed = _query?.substring(1).toLowerCase();
    if (typed == null) return const [];
    final usable = _queryLeads ? _commands : _commands.where((c) => c.inline);
    return [
      ...usable.where((c) => c.name.startsWith(typed)),
      ...usable.where((c) => !c.name.startsWith(typed) && c.name.contains(typed)),
    ];
  }

  /// Handles [event] while the popup shows [matches]; false when the input
  /// gets the key. Enter completes and runs a command that stands alone, as in
  /// pi; with other text around it, Enter only completes, and the next one sends.
  bool _onPopupKey(KeyboardEvent event, List<_Command> matches) {
    switch (event.logicalKey) {
      case LogicalKey.arrowUp:
        setState(() => _marked = (_marked - 1) % matches.length);
      case LogicalKey.arrowDown:
        setState(() => _marked = (_marked + 1) % matches.length);
      case LogicalKey.escape:
        setState(() => _query = null);
      case LogicalKey.tab when !event.isShiftPressed:
        setState(() => _complete(matches[_marked]));
      case LogicalKey.enter when !event.isShiftPressed:
        final command = '/${matches[_marked].name}';
        if (_input.text.trim() == _query) {
          _submit(command);
        } else if (command == _query) {
          return false;
        } else {
          setState(() => _complete(matches[_marked]));
        }
      default:
        return false;
    }
    return true;
  }

  /// Copies [text] with OSC 52, which also works over SSH, and shows `Copied` for a moment.
  void _copy(String text) {
    ClipboardManager.copy(text);
    _copied?.cancel();
    setState(() => _copied = Timer(const Duration(seconds: 2), () => setState(() => _copied = null)));
  }

  bool _onKey(KeyboardEvent event) {
    _cursorDue = false;
    final ctrlCBefore = _ctrlC;
    _ctrlC = event.matches(LogicalKey.keyC, ctrl: true);
    if (_ctrlC) {
      final selection = _input.selection;
      if (!selection.isCollapsed) {
        _copy(_input.text.substring(selection.start, selection.end));
        setState(() => _input.selection = TextSelection.collapsed(offset: selection.end));
        // It copied: the next Ctrl+C clears and does not exit.
        _ctrlC = false;
        return true;
      }
      ctrlCBefore ? _quit() : setState(() => _setInput(''));
      _shown = null;
      return true;
    }
    if (_matches case final matches when matches.isNotEmpty && _onPopupKey(event, matches)) return true;
    if (_keymap.actionOf(event) case final action?) {
      _act(action);
      return true;
    }
    if (event.matches(LogicalKey.arrowUp, shift: false)) return _browse(-1);
    if (event.matches(LogicalKey.arrowDown, shift: false)) return _browse(1);
    if (event.matches(LogicalKey.tab)) {
      // Only a `/command` name completes, not its arguments.
      if (_typedCommand case final typed?) {
        _tabDue = true;
        setState(() => _openPopup(typed));
      }
      return true;
    }
    return _keymap.isIdle(event);
  }

  /// Work of the turn before, such as a memory retain, can hold the exit for seconds.
  void _quit() {
    setState(() => _quitting = true);
    (component.onQuit ?? shutdownApp)();
  }

  /// Runs the action [id] of [Keymap].
  void _act(String id) {
    switch (id) {
      case 'app.interrupt':
        if (_panel && !_wide) {
          setState(() => _panel = false);
        } else if (_busy) {
          component.send({'type': 'cancel'});
        }
      case 'app.exit':
        if (_input.text.isEmpty) _quit();
      case 'app.session.new':
        _run('/new');
      case 'app.session.resume':
        _run('/resume');
      case 'app.session.tree':
        _run('/tree');
      case 'app.session.fork':
        _run('/fork');
      case 'app.model.select':
        _run('/model');
      case 'app.thinking.cycle':
        final levels = _levels;
        if (levels.isEmpty) return;
        _setLevel(levels[(levels.indexOf('${_model['level']}') + 1) % levels.length]);
      case 'app.tools.expand':
        setState(_toggleAll);
      case 'app.thinking.toggle':
        setState(() => _showThinking(!_thinkingOpen));
      case 'app.widgets.toggle':
        setState(() => _wide ? _sidebar = !_sidebar : _panel = !_panel);
      case 'tui.altScreen.pageUp':
        _scroll.pageUp();
      case 'tui.altScreen.pageDown':
        _scroll.pageDown();
      case 'tui.altScreen.bottom':
        _scroll.scrollToBottom();
      case _ when id.startsWith('tui.editor.'):
        _edit(id);
      case _ when id.startsWith('/'):
        _run(id);
      default:
        component.send({'type': 'key', 'key': _extensionKeys[id]});
    }
  }

  /// The first key of the action [id], for a hint; `click` when it has none.
  String _keyHint(String id) => _keymap.keysOf(id).firstOrNull ?? 'click';

  /// Opens the picker of the key bindings: the actions, then the commands.
  /// Enter waits for the new key of the marked one, and each change is saved at once.
  void _pickKey([int marked = 0]) {
    final all = <KeyAction>[
      ..._keymap.actions,
      for (final c in _commands) (id: '/${c.name}', description: c.description ?? '', keys: const []),
    ];
    String name(KeyAction a) => a.id.startsWith('/') ? a.id : a.description;
    String keys(KeyAction a) => _keymap.keysOf(a.id).join(', ');
    final longest = _keymap.actions.fold(0, (longest, a) => max(longest, a.description.length));
    void change(int i, void Function() save) {
      String? failure;
      try {
        save();
      } catch (e) {
        failure = '$e';
      }
      setState(() {
        if (failure != null) _blocks.add(_Note('error: /keys: $failure', Colors.red));
        _pickKey(i);
      });
    }

    void ask(int i, [String? problem]) {
      final action = all[i];
      final now = keys(action);
      _picker = KeyInput(
        title: [
          ?problem,
          '${name(action)}${now.isEmpty ? '' : ' ($now)'}: press the new key',
          'backspace: no key',
          'delete: the default',
          'esc goes back',
        ].join(' · '),
        onKey: (event) {
          final key = Keymap.nameOf(event);
          if (key == 'backspace') return change(i, () => _keymap.set(action.id, null));
          if (key == 'delete') return change(i, () => _keymap.reset(action.id));
          final wrong = Keymap.problem(key);
          if (wrong != null) return setState(() => ask(i, '${key ?? 'that'} $wrong'));
          change(i, () => _keymap.set(action.id, key));
        },
        onClose: () => setState(() => _pickKey(i)),
      );
    }

    _picker = Picker(
      key: const ValueKey('keys'),
      title: 'keys',
      keys: 'enter changes · esc closes',
      labelWidth: longest,
      initial: '$marked',
      items: [
        for (final (i, a) in all.indexed)
          (
            id: '$i',
            label: name(a),
            detail: [keys(a).isEmpty ? '-' : keys(a), if (a.id.startsWith('/')) a.description else a.id].join(' · '),
          ),
      ],
      onSelect: (id) => setState(() => ask(int.parse(id))),
      onClose: () => setState(() => _picker = null),
    );
  }

  /// Puts [text] into the input at the cursor, in place of a selection.
  void _insert(String text) {
    final selection = _input.selection;
    final edited = _input.text.replaceRange(selection.start, selection.end, text);
    _input.text = edited;
    _input.selection = TextSelection.collapsed(offset: selection.start + text.length);
    _onEdit(edited);
  }

  /// Runs the editor action [id]: moves or deletes by word or to an end of the line.
  /// Nocterm's text field has only some of these.
  void _edit(String id) {
    final (text, at) = (_input.text, _input.selection.extentOffset);
    final lineStart = text.lastIndexOf('\n', at == 0 ? 0 : at - 1) + 1;
    final lineEnd = text.indexOf('\n', at) < 0 ? text.length : text.indexOf('\n', at);
    final (start, end) = switch (id) {
      'tui.editor.cursorWordLeft' || 'tui.editor.deleteWordBackward' => (_wordStart(text, at), at),
      'tui.editor.cursorWordRight' || 'tui.editor.deleteWordForward' => (at, _wordEnd(text, at)),
      'tui.editor.cursorLineStart' || 'tui.editor.deleteToLineStart' => (lineStart, at),
      _ => (at, lineEnd),
    };
    if (start == end) return;
    if (id.startsWith('tui.editor.cursor')) {
      setState(() => _input.selection = TextSelection.collapsed(offset: start == at ? end : start));
      return;
    }
    final edited = text.replaceRange(start, end, '');
    setState(() {
      _input.text = edited;
      _input.selection = TextSelection.collapsed(offset: start);
    });
    _onEdit(edited);
  }

  /// The start of the word before [at]: spaces, then a run of word
  /// characters or of other signs, as in pi.
  static int _wordStart(String text, int at) {
    var i = at;
    while (i > 0 && _isSpace(text[i - 1])) {
      i--;
    }
    final kind = i > 0 && _isWord(text[i - 1]);
    while (i > 0 && !_isSpace(text[i - 1]) && _isWord(text[i - 1]) == kind) {
      i--;
    }
    return i;
  }

  /// The end of the word after [at], the mirror of [_wordStart].
  static int _wordEnd(String text, int at) {
    var i = at;
    while (i < text.length && _isSpace(text[i])) {
      i++;
    }
    final kind = i < text.length && _isWord(text[i]);
    while (i < text.length && !_isSpace(text[i]) && _isWord(text[i]) == kind) {
      i++;
    }
    return i;
  }

  static bool _isSpace(String c) => c.trim().isEmpty;
  static bool _isWord(String c) => RegExp(r'[\p{L}\p{N}_]', unicode: true).hasMatch(c);

  /// Up ([step] -1) on the top line of the input shows the previous prompt;
  /// Down (1) on the bottom line shows the next one, and after the newest the
  /// draft. On any other line the key moves the cursor: returns false.
  bool _browse(int step) {
    final (text, cursor) = (_input.text, _input.selection.extentOffset);
    final onEdge = step < 0 ? !text.substring(0, cursor).contains('\n') : !text.substring(cursor).contains('\n');
    final prompts = _history.prompts;
    if (!onEdge || prompts.isEmpty) return false;
    final current = _shown ?? prompts.length;
    final next = (current + step).clamp(0, prompts.length);
    if (next == current) return true;
    if (_shown == null) _draft = text;
    _shown = next == prompts.length ? null : next;
    setState(() => _setInput(_shown == null ? _draft : prompts[next]));
    return true;
  }

  /// Opens or closes all thinking text, also what comes later.
  void _showThinking(bool open) {
    _thinkingOpen = open;
    for (final thinking in _blocks.whereType<_Thinking>()) {
      thinking.open = open;
    }
  }

  /// Ctrl+O: opens or closes thinking text, texts of extensions, compaction summaries and every tool group and call.
  void _toggleAll() {
    _expanded = !_expanded;
    for (final compaction in _blocks.whereType<_Compaction>()) {
      compaction.open = _expanded;
    }
    for (final extra in _blocks.whereType<_Extra>()) {
      extra.open = _expanded;
    }
    _showThinking(_expanded);
    for (final group in _blocks.whereType<_ToolGroup>()) {
      group.open = _expanded;
      for (final tool in group.tools) {
        tool.open = _expanded;
      }
    }
  }

  @override
  Component build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      // Nocterm unmounts what a LayoutBuilder dropped only in the next frame. Until then the timer of a dropped
      // spinner still ticks, on an element that must not rebuild. So this unmounts it at the end of this frame.
      SchedulerBinding.instance.addPostFrameCallback((_) => NoctermBinding.instance.buildOwner.finalizeTree());
      final widgets = shownWidgets(_widgets, _places);
      final width = constraints.maxWidth.toInt();
      _wide = width >= wideScreen;
      final beside = _wide && _sidebar && widgets.isNotEmpty;
      final narrow = !_wide && widgets.isNotEmpty;
      final replaced = {
        if (beside || narrow)
          for (final item in widgets) ?item.widget['replaces'],
      };
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _main(replaced, [
              // The picker needs the rows of the panel.
              if (narrow && _panel && _picker == null)
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: panelHeight(constraints.maxHeight).toDouble()),
                  child: _widgetList(widgets, width, columns: width >= 100 ? 3 : 1),
                ),
              if (narrow)
                SummaryRow(widgets: widgets, width: width, open: _panel, onTap: () => setState(() => _panel = !_panel)),
            ]),
          ),
          if (beside) ...[
            const VerticalDivider(color: Colors.brightBlack),
            SizedBox(width: sidebarWidth - 1, child: _widgetList(widgets, sidebarWidth - 1)),
          ],
        ],
      );
    },
  );

  Component _widgetList(List<({String id, Map<String, Object?> widget})> widgets, int width, {int columns = 1}) =>
      _copyable(
        WidgetList(
          widgets: widgets,
          width: width,
          columns: columns,
          folded: _folded,
          onFold: (id) => setState(() {
            if (!_folded.remove(id)) _folded.add(id);
          }),
        ),
      );

  /// The screen without the sidebar. [summary] stands above the rule of the input; the footer leaves out the
  /// status items in [replaced], because a widget shows them.
  Component _main(Set<Object?> replaced, List<Component> summary) {
    return Column(
      children: [
        _copyable(_header()),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              CopyArea(
                onCopy: _copy,
                child: _page != null
                    ? _renderPage(_page!)
                    : ListView.builder(
                        controller: _scroll,
                        itemCount: _blocks.length,
                        // One column of left padding, as in pi; one blank line between blocks.
                        itemBuilder: (context, i) => Padding(
                          padding: EdgeInsets.only(
                            left: _hasOwnEdge(_blocks[i]) ? 0 : 1,
                            top: 1,
                            // A hint at the end keeps off the rule above the input.
                            bottom: i == _blocks.length - 1 && _blocks[i] is _Hint ? 1 : 0,
                          ),
                          child: _render(_blocks[i]),
                        ),
                      ),
              ),
              if (!_following && _page == null) _jumpLabel(),
              if (_copied != null) Positioned(top: 0, right: 0, child: const Text(' Copied ', style: _labelStyle)),
            ],
          ),
        ),
        // While a turn runs, as pi: the state shows here, not in the input (#23).
        // Left-aligned: the outer column centres a line narrower than the screen.
        if (_quitting)
          _copyable(
            const Align(
              alignment: Alignment.centerLeft,
              child: Spinner(label: 'saving…'),
            ),
          )
        else if (_busy)
          _copyable(const Align(alignment: Alignment.centerLeft, child: Spinner()))
        else if (_progress case final label?)
          _copyable(
            Align(
              alignment: Alignment.centerLeft,
              child: Spinner(label: label),
            ),
          ),
        if (_queue() case final rows when rows.isNotEmpty) _copyable(Column(children: rows)),
        ...summary,
        _copyable(_rule()),
        ?_picker,
        if (_picker == null)
          TextField(
            controller: _input,
            focused: _picker == null,
            // No line limit: the input grows to show every line.
            maxLines: null,
            onChanged: _onEdit,
            onSubmitted: _submit,
            onKeyEvent: _onKey,
          ),
        const Divider(),
        if (_picker == null)
          if (_popup() case final rows when rows.isNotEmpty) _copyable(Column(children: rows)),
        _copyable(_footer(replaced)),
      ],
    );
  }

  Component _renderPage(List<String> lines) => ListView.builder(
    controller: _pageScroll,
    itemCount: lines.length,
    itemBuilder: (context, i) => Padding(
      padding: const EdgeInsets.only(left: 1),
      child: Text(lines[i], style: i == 0 ? const TextStyle(fontWeight: FontWeight.bold) : null),
    ),
  );

  /// One row above the input for each prompt or command that waits. A prompt
  /// joins the running turn after this step: the reply that streams, with its
  /// tool calls. A command waits for the end of the turn, and what follows it too.
  List<Component> _queue() {
    final grey = TextStyle(color: Colors.grey);
    final waiting = _sent.where((s) => s.block == null).toList();
    final command = waiting.indexWhere((s) => s.command != null);
    return [
      for (final (i, sent) in waiting.indexed)
        Row(
          children: [
            Expanded(
              child: RichText(
                maxLines: 1,
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: command >= 0 && i >= command ? ' queued, after this turn: ' : ' queued, after this step: ',
                      style: TextStyle(color: Colors.yellow),
                    ),
                    TextSpan(text: sent.text.split('\n').first, style: grey),
                  ],
                ),
              ),
            ),
          ],
        ),
    ];
  }

  /// Makes the text of a part outside the transcript selectable. Each part has
  /// its own area: in one with the transcript, a drag over the footer would scroll it.
  Component _copyable(Component part) => CopyArea(onCopy: _copy, child: part);

  /// The completion popup under the input, as in pi: at most [Picker.rows]
  /// commands around the marked one, then `(marked/all)` when more match.
  List<Component> _popup() {
    final matches = _matches;
    if (matches.isEmpty) return const [];
    final last = (matches.length - Picker.rows).clamp(0, matches.length);
    final first = (_marked - Picker.rows ~/ 2).clamp(0, last);
    final grey = TextStyle(color: Colors.grey);
    final accent = TextStyle(color: const MarkdownColors().bullet);
    // The description column of pi.
    const nameWidth = 32;
    return [
      for (final (i, command) in matches.indexed.skip(first).take(Picker.rows))
        Row(
          children: [
            Expanded(
              child: RichText(
                maxLines: 1,
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: ' ${i == _marked ? '→' : ' '} ${command.name.padRight(nameWidth)}',
                      style: i == _marked ? accent : null,
                    ),
                    TextSpan(text: command.description ?? '', style: i == _marked ? accent : grey),
                  ],
                ),
              ),
            ),
          ],
        ),
      if (matches.length > Picker.rows)
        Row(
          children: [Expanded(child: Text('   (${_marked + 1}/${matches.length})', style: grey))],
        ),
    ];
  }

  /// A label over the transcript: selectedBg and text of pi's dark theme.
  static const _labelStyle = TextStyle(color: Color(0xdee0e1), backgroundColor: Color(0x213b49));

  /// The label over the last row of the transcript while it does not follow
  /// new output, as in pi. A click on it, or Ctrl+End, goes to the end.
  Component _jumpLabel() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          GestureDetector(
            onTap: _scroll.scrollToBottom,
            child: Text(' ↓ Jump to latest message · ${_keyHint('tui.altScreen.bottom')} ', style: _labelStyle),
          ),
        ],
      ),
    );
  }

  /// The rule above the input. Bar status items sit in it, as in pi:
  /// `── ● READY 〉 model · level ─────`, each item in its own color.
  Component _rule() {
    final items = [
      for (final item in _status.values)
        if (item.position == 'bar') item,
    ];
    if (items.isEmpty) return const Divider();
    final rule = TextStyle(color: Colors.grey);
    final fallback = _color('bar', 'color') ?? Colors.grey;
    return Row(
      children: [
        RichText(
          maxLines: 1,
          text: TextSpan(
            children: [
              TextSpan(text: '── ', style: rule),
              for (final (i, item) in items.indexed) ...[
                if (i > 0) const TextSpan(text: ' '),
                TextSpan(
                  text: item.text,
                  style: TextStyle(color: item.color ?? fallback, backgroundColor: _color('bar', 'background')),
                ),
              ],
              const TextSpan(text: ' '),
            ],
          ),
        ),
        Expanded(child: Divider()),
      ],
    );
  }

  /// The first line of the screen: `den ~/project · branch · session name`.
  Component _header() {
    final place = ['den ${_tilde('${_session['cwd']}')}', ?_session['branch'], ?_name].join(' · ');
    return Row(
      children: [
        Expanded(
          child: Text(' $place', style: TextStyle(color: Colors.grey), maxLines: 1),
        ),
      ],
    );
  }

  /// [path] with the home directory as `~`.
  String _tilde(String path) {
    final home = component.home;
    if (home == null || home.isEmpty || !path.startsWith(home)) return path;
    final rest = path.substring(home.length);
    // `/home/me2` is not inside `/home/me`.
    return rest.isEmpty || rest.startsWith('/') || rest.startsWith(r'\') ? '~$rest' : path;
  }

  /// One row of chips, wrapped when the screen is narrow: the left status
  /// items, the context meter; at the right end the right status items and
  /// `(provider) model • level`. Each item has the color its extension gave.
  /// The items in [replaced] are left out; `meter` is the context meter.
  Component _footer(Set<Object?> replaced) {
    final grey = TextStyle(color: Colors.grey);
    List<InlineSpan> chips(String position) => [
      for (final MapEntry(key: id, value: item) in _status.entries)
        if (item.position == position && !replaced.contains(id))
          TextSpan(
            text: item.text,
            style: TextStyle(color: item.color ?? Colors.grey),
          ),
    ];
    final separator = TextSpan(text: ' ${_style['footer']?['separator'] ?? '·'} ', style: grey);
    List<InlineSpan> join(List<InlineSpan> chips) => [
      for (final (i, chip) in chips.indexed) ...[if (i > 0) separator, chip],
    ];
    final (model, level) = (_model['model'], _model['level']);
    final right = [
      ...chips('right'),
      if (_style['footer']?['model'] != false)
        TextSpan(
          text: _model['provider'] == null
              ? 'no model'
              : ['(${_model['provider']})${model == null ? '' : ' $model'}', ?level].join(' • '),
          style: grey,
        ),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: RichText(
            text: TextSpan(children: join([...chips('left'), if (!replaced.contains('meter')) ?_meterChip()])),
          ),
        ),
        if (right.isNotEmpty)
          RichText(
            text: TextSpan(
              children: [
                const TextSpan(text: ' '),
                ...join(right),
                // A drag cannot select the last column of the screen.
                const TextSpan(text: ' '),
              ],
            ),
          ),
      ],
    );
  }

  /// The context use as a bar and numbers, `█▌       15.9% of 1.0M`, in the
  /// colors and with the 50% and 70% limits of pi-atelier; null with no limit.
  InlineSpan? _meterChip() {
    final (used, limit) = (_meter?['used'], _meter?['limit']);
    if (used is! num || limit is! num || limit <= 0) return null;
    final percent = used / limit * 100;
    final color = percent >= 70
        ? const Color(0xff5d73)
        : percent >= 50
        ? const Color(0xff9f43)
        : const Color(0x6ea8fe);
    const cells = 8;
    final eighths = (percent.clamp(0, 100) / 100 * cells * 8).round();
    final bar = '█' * (eighths ~/ 8) + const ['', '▏', '▎', '▍', '▌', '▋', '▊', '▉'][eighths % 8];
    return TextSpan(
      children: [
        TextSpan(
          text: bar.padRight(cells),
          style: TextStyle(color: color, backgroundColor: const Color(0x3a3d42)),
        ),
        TextSpan(
          text: ' ${percent.toStringAsFixed(1)}%',
          style: TextStyle(color: color),
        ),
        TextSpan(
          text: ' of ${formatTokens(limit.toInt())}',
          style: TextStyle(color: Colors.grey),
        ),
      ],
    );
  }

  /// Whether [block] draws a box from the left edge of the screen, as in pi;
  /// the box pads its text itself.
  bool _hasOwnEdge(_Block block) => switch (block) {
    _Prompt() => _color('prompt', 'background') != null,
    _ToolGroup() => _style['tool']?['border'] != null,
    _ => false,
  };

  /// A sent prompt: `> text`, or with a `prompt` background a tinted box
  /// with one row and one column of padding and no `>`, as in pi.
  Component _renderPrompt(String text) {
    final background = _color('prompt', 'background');
    final style = TextStyle(color: _color('prompt', 'color') ?? Colors.cyan, backgroundColor: background);
    if (background == null) return Text('> $text', style: style);
    // The row makes the box as wide as the screen.
    return Row(
      children: [
        Expanded(
          child: Container(
            color: background,
            padding: const EdgeInsets.all(1),
            child: Text(text, style: style),
          ),
        ),
      ],
    );
  }

  Component _render(_Block block) => switch (block) {
    _Note(:final text, :final color) => Text(text, style: TextStyle(color: color)),
    _Hint(:final text) => Text('· ${text.replaceAll('\n', '\n  ')}', style: TextStyle(color: Colors.grey)),
    _Extra() => _renderExtra(block),
    _Prompt(:final text) => _renderPrompt(text),
    _Stamp(:final at, :final took) => Text(
      '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')} · '
      '${(took.inMilliseconds / 1000).toStringAsFixed(1)}s',
      style: TextStyle(color: _color('reply', 'color') ?? Colors.grey),
    ),
    _Reply() => block.view(_style, _renderReply),
    _ToolGroup() => _renderGroup(block),
    _Thinking() => _renderThinking(block),
    _Compaction() => _renderCompaction(block),
  };

  /// A block of a reply, with buttons that copy it while the mouse is on it.
  Component _cell(Component block, List<CopyAction> actions) => CopyCell(actions: actions, onCopy: _copy, child: block);

  /// Markdown ([Markdown]), or with a `code` style, markdown parts between framed code
  /// blocks. A frame has the border and color of the style, and the language
  /// as its title when `label` is true. A fence still open while the reply
  /// streams frames the rest.
  Component _renderReply(String text) {
    final code = _style['code'];
    if (code == null) return Markdown(text.trimRight(), cell: _cell);
    final color = _color('code', 'color') ?? Colors.grey;
    final border = BoxBorder.all(color: color, style: BoxBorderStyle.values.byName('${code['border'] ?? 'solid'}'));
    final parts = [
      for (final part in _splitFences(text))
        if (part.lang == null)
          if (part.body.trim().isNotEmpty) Markdown(part.body.trimRight(), cell: _cell) else ...[]
        else
          _cell(
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                border: border,
                title: code['label'] == true && part.lang!.isNotEmpty
                    ? BorderTitle(
                        text: part.lang!,
                        style: TextStyle(color: color),
                      )
                    : null,
              ),
              child: Text(part.body.trimRight(), style: TextStyle(color: const MarkdownColors().codeBlock)),
            ),
            [(label: 'copy', text: part.body.trimRight())],
          ),
    ];
    // One blank line between parts, as between markdown blocks.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, part) in parts.indexed) ...[if (i > 0) const Text(''), part],
      ],
    );
  }

  /// `Thinking...` in dim italic, as pi shows hidden thinking; open, the
  /// whole text in the same style. A click opens or closes it.
  Component _renderThinking(_Thinking thinking) {
    final style = TextStyle(color: Colors.grey, fontStyle: FontStyle.italic);
    return GestureDetector(
      onTap: () => setState(() => thinking.open = !thinking.open),
      child: Text(thinking.open ? '${thinking.text}'.trimRight() : 'Thinking...', style: style),
    );
  }

  /// `▸ skill grilling`; open, the text that the model got too. A click opens or closes it.
  Component _renderExtra(_Extra extra) {
    return GestureDetector(
      onTap: () => setState(() => extra.open = !extra.open),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${extra.open ? '▾' : '▸'} ${extra.title}',
                  // customMessageLabel of pi's dark theme.
                  style: const TextStyle(color: Color(0x9575cd), fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' (${_keyHint('app.tools.expand')} to ${extra.open ? 'collapse' : 'show'})',
                  style: TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
          if (extra.open)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 1),
              child: Text(extra.text, style: TextStyle(color: Colors.grey)),
            ),
        ],
      ),
    );
  }

  /// `▸ Compacted the context: 249k → about 107k tokens`, then what the summary
  /// replaced; open, the summary too. A click opens or closes it.
  Component _renderCompaction(_Compaction compaction) {
    final grey = TextStyle(color: Colors.grey);
    final data = compaction.data;
    String count(Object? n, String noun) => '$n $noun${n == 1 ? '' : 's'}';
    final size = switch ((data['before'], data['after'])) {
      (final int before, final int after) => ': ${formatTokens(before)} → about ${formatTokens(after)} tokens',
      _ => '',
    };
    return GestureDetector(
      onTap: () => setState(() => compaction.open = !compaction.open),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(text: '${compaction.open ? '▾' : '▸'} Compacted the context$size'),
                TextSpan(
                  text: ' (${_keyHint('app.tools.expand')} to ${compaction.open ? 'collapse' : 'show the summary'})',
                  style: grey,
                ),
              ],
            ),
          ),
          if (data['prompts'] != null)
            Text(
              '  A summary replaces ${count(data['prompts'], 'prompt')} and ${count(data['tool_calls'], 'tool call')}. '
              'The last prompt and all after it stay in full.',
              style: grey,
            ),
          if (compaction.open) Padding(padding: const EdgeInsets.all(1), child: Markdown('${data['summary']}'.trim())),
        ],
      ),
    );
  }

  /// A group: its summary line, then the call lines that show. With a `tool`
  /// style the group sits in a frame with the border and color of the style.
  /// A click anywhere on a row counts, also right of its text. The click areas
  /// lie side by side: of two nested ones, Nocterm would run both.
  Component _renderGroup(_ToolGroup group) {
    final accent = _color('tool', 'color') ?? Colors.magenta;
    // A closed group still shows the calls that run or failed.
    final shown = group.open ? group.tools : group.tools.where((t) => t.result == null || t.isError);
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          onTap: () => setState(() => group.open = !group.open),
          child: RichText(
            text: TextSpan(
              children: [
                TextSpan(
                  text: '${group.open ? '▾' : '▸'} ${groupSummary([for (final t in group.tools) t.name])}',
                  style: TextStyle(color: accent, fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' (${_keyHint('app.tools.expand')} to ${group.open ? 'collapse' : 'expand'})',
                  style: TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
        for (final tool in shown) _renderTool(tool),
      ],
    );
    final border = _style['tool']?['border'];
    if (border == null) return column;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 1),
      decoration: BoxDecoration(
        border: BoxBorder.all(color: accent, style: BoxBorderStyle.values.byName('$border')),
      ),
      child: column,
    );
  }

  /// A call line, `▸ ✓ read a.txt`; under it the output: all of it when the
  /// call is open, the first lines while it runs, the first error line when
  /// it failed. A click on any of it opens or closes the call.
  Component _renderTool(_Tool tool) {
    final result = tool.result;
    final body = result ?? '${tool.output}'.trimRight();
    final lines = body.isEmpty ? const <String>[] : body.split('\n');
    final limit = tool.open ? lines.length : (result == null ? shortResultLines : (tool.isError ? 1 : 0));
    final cut = lines.length > limit;
    final shown = cut ? lines.take(limit) : lines;
    final (mark, markColor) = switch ((result, tool.isError)) {
      (null, _) => ('…', Colors.grey),
      (_, true) => ('✗', Colors.red),
      _ => ('✓', Colors.green),
    };
    final output = tool.isError ? Colors.red : Colors.grey;
    return GestureDetector(
      onTap: () => setState(() => tool.open = !tool.open),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          RichText(
            text: TextSpan(
              children: [
                TextSpan(text: '  ${tool.open ? '▾' : '▸'} '),
                TextSpan(
                  text: '$mark ',
                  style: TextStyle(color: markColor),
                ),
                TextSpan(
                  text: tool.name,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                TextSpan(
                  text: ' ${callArgument(tool.name, tool.input)}',
                  style: TextStyle(color: Colors.magenta),
                ),
              ],
            ),
            maxLines: tool.open ? null : 1,
          ),
          if (result == null) Text('    running…', style: TextStyle(color: Colors.grey)),
          for (final line in shown) Text('    $line', style: TextStyle(color: output)),
          if (cut && limit > 0)
            Text('    … ${lines.length - limit} more lines (click to open)', style: TextStyle(color: Colors.grey)),
        ],
      ),
    );
  }
}

/// [tokens] in short form, as pi: `950`, `8.6k`, `159k`, `1.0M`.
String formatTokens(int tokens) => switch (tokens) {
  < 1000 => '$tokens',
  < 10000 => '${(tokens / 1000).toStringAsFixed(1)}k',
  < 1000000 => '${(tokens / 1000).round()}k',
  _ => '${(tokens / 1000000).toStringAsFixed(1)}M',
};

/// `[verb, one, many]` of the group summary, by tool name. Tools with the
/// same verb and noun count together, as in pi-compact-tools.
const _groupLabels = {
  'read': ('read', 'file', 'files'),
  'bash': ('ran', 'command', 'commands'),
  'edit': ('edited', 'file', 'files'),
  'write': ('wrote', 'file', 'files'),
  'grep': ('searched', 'pattern', 'patterns'),
  'find': ('searched', 'pattern', 'patterns'),
  'ls': ('listed', 'directory', 'directories'),
  'codemode': ('ran', 'script', 'scripts'),
};

/// The summary of a tool group with calls of [names], in first-seen order:
/// `Read 2 files, searched 1 pattern, ran 1 command`.
String groupSummary(List<String> names) {
  final counts = <(String, String, String), int>{};
  for (final name in names) {
    final label = _groupLabels[name] ?? ('called', 'tool', 'tools');
    counts[label] = (counts[label] ?? 0) + 1;
  }
  final text = [
    for (final MapEntry(key: (verb, one, many), value: n) in counts.entries) '$verb $n ${n == 1 ? one : many}',
  ].join(', ');
  return text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
}

/// The main argument of a call, as the call line shows it: the path of a
/// file tool, `$ command` for bash (`& command` in the background), the pattern of a search, else the input
/// as JSON.
String callArgument(String name, Object? input) {
  final args = input is Map ? input : const {};
  return switch ((name, args)) {
    ('bash', {'command': final String command, 'background': true}) => '& ${command.split('\n').first}',
    ('bash', {'command': final String command}) => '\$ ${command.split('\n').first}',
    ('bash', {'job': final int job}) => args['stop'] == true ? 'stop job $job' : 'job $job',
    (_, {'path': final String path}) => path,
    (_, {'pattern': final String pattern}) => pattern,
    _ => jsonEncode(input),
  };
}

/// Splits markdown [text] at its ``` fences: parts with a null `lang` are
/// markdown; the others are the bodies of code blocks with their language
/// (empty when the fence names none).
List<({String? lang, String body})> _splitFences(String text) {
  final parts = <({String? lang, String body})>[];
  final body = StringBuffer();
  String? lang;
  for (final line in text.split('\n')) {
    final fence = RegExp(r'^\s*```\s*(\S*)').firstMatch(line);
    if (fence == null) {
      body.writeln(line);
      continue;
    }
    parts.add((lang: lang, body: '$body'));
    body.clear();
    lang = lang == null ? fence[1]! : null;
  }
  parts.add((lang: lang, body: '$body'));
  return parts;
}
