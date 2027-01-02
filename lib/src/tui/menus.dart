import 'dart:convert';
import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';

import '../core/commands.dart';
import '../core/settings.dart' show Option, lastUsed;
import '../core/widgets.dart' show WidgetPlace, widgetPlacesJson;
import 'format.dart';
import 'items.dart';
import 'keymap.dart';
import 'line.dart' show cutText, textWidth;
import 'long_column.dart';
import 'markdown.dart';
import 'motion.dart';
import 'picker.dart';
import 'session_tree.dart';
import 'source_text.dart';
import 'theme.dart';
import 'tree.dart';
import 'widgets.dart';

/// The commands of a `commands` message and [clientCommands], by name.
List<Command> commandsOf(Map<String, Object?> message) => [
  ...clientCommands.values,
  for (final c in (message['commands'] as List? ?? const []).cast<Map>()) Command.fromJson(c),
]..sort((a, b) => a.name.compareTo(b.name));

/// An option in `/settings`: the extension that has it, and its saved value.
typedef _Setting = ({String owner, Option option, Object? value});

/// The list of /[command] in its [menu]. [problem]: the error of its last action.
typedef _CommandList = ({Component menu, String command, Map<Object?, Object?> list, String? problem});

/// Opens a menu with [models]. [loading]: what it still waits for, or null.
typedef _ShowModels = void Function(List<Map<Object?, Object?>> models, String? loading);

/// The commands that open a menu: `/resume`, `/model`, `/thinking`, `/theme`, `/extensions`, `/keys`, `/tree`,
/// `/context`, `/settings` and `/widgets`, and the commands of extensions that return a list.
///
/// [run] starts one. Most ask the core first, so [receive] gets each message
/// and opens the menu when the answer comes. [current] is the open menu, which
/// takes the keys. [run] and [receive] change the state at once: call them
/// inside a `setState`. Later changes go through [update].
class Menus {
  Menus({
    required this.send,
    required this.update,
    required this.session,
    required this.keymap,
    required this.board,
    required this.items,
    required this.options,
    required this.themes,
    required this.theme,
    required this.note,
    required this.toolFacts,
  });

  final void Function(Map<String, Object?> message) send;

  /// Runs a change of the state and draws the screen again.
  final void Function(void Function() change) update;

  /// The last `session` message with the changes since then.
  final Map<String, Object?> Function() session;
  final Keymap keymap;
  final WidgetBoard board;

  /// All items of the screen.
  final List<ScreenItem> Function() items;

  /// The options of den that `/widgets` changes too, by key, as the core has them.
  final Map<String, Object?> options;
  final Themes themes;

  /// The name of the theme that the user chose.
  final String Function() theme;

  /// Adds a line to the transcript.
  final void Function(String text, String color) note;

  /// How the calls of the loaded tools show now.
  final ToolFacts Function() toolFacts;

  /// The open [Picker], [LineInput] or [KeyInput]; null when none shows.
  Component? get current => _current;
  Component? _current;

  /// The theme that `/theme` marks, only while its menu shows: the answer to an earlier command can replace it.
  String? get previewedTheme => identical(_current, _themePicker) ? _markedTheme : null;
  Component? _themePicker;

  /// [options] with the changes in `/widgets` that are not saved yet, only while its menu shows.
  Map<String, Object?> get previewedOptions =>
      identical(_current, _itemPicker) ? {...options, ..._changedOptions} : options;
  Component? _itemPicker;
  Map<String, Object?> _changedOptions = const {};
  String? _markedTheme;

  /// What shows in place of the transcript; null shows the transcript. It stays the same component while it is open, so
  /// its text is colored once.
  Component? get page => _page;
  Component? _page;
  final pageScroll = ScrollController();

  /// The last list of a command that showed, also after its menu closed.
  _CommandList? _list;

  /// Whether the next `commands` message opens `/keys`.
  bool _keysDue = false;

  /// The open menu that lists models, and what draws it again with those of a `models` message.
  Component? _modelPicker;
  _ShowModels? _showModels;

  void dispose() => pageScroll.dispose();

  void _close() => update(() => _current = _page = null);

  /// Runs the command [name] with [args], which it accepts; false when it opens no menu.
  bool run(String name, String args) {
    switch (name) {
      case 'resume' when args.isEmpty:
        send({'type': 'sessions'});
      case 'model':
        _openModels(_pickModel);
      case 'thinking':
        args.isEmpty ? _pickLevel() : setLevel(args);
      case 'theme':
        args.isEmpty ? _pickTheme() : _setTheme(args);
      case 'extensions':
        send({'type': 'extensions'});
      case 'keys':
        _keysDue = true;
        send({'type': 'commands'});
      case 'tree':
        send({'type': 'tree'});
      case 'context':
        send({'type': 'context'});
      case 'settings':
        send({'type': 'settings'});
      case 'widgets':
        _pickItem(placesOf(items(), board.places));
      default:
        return false;
    }
    return true;
  }

  /// Opens the menu that waits for the message [m], if any.
  void receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'sessions':
        _pickSession(m['sessions'] as List? ?? const []);
      // The user can have closed the menu while a provider still answers.
      case 'models' when _modelPicker != null && identical(_current, _modelPicker):
        final loading = (m['loading'] as List? ?? const []).join(', ');
        _showModels!((m['models'] as List).cast<Map>(), loading.isEmpty ? null : loading);
        _modelPicker = _current;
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
        _descriptions = m['descriptions'] as Map? ?? const {};
        _pickSetting([
          for (final s in (m['settings'] as List? ?? const []).cast<Map>())
            (
              owner: '${s['extension']}',
              option: Option.fromJson('${s['key']}', s, ofDen: s['extension'] == 'den'),
              value: s['value'],
            ),
        ]);
      case 'command_end' when m['list'] is Map:
        final command = '${m['name']}';
        // It can come after a turn, when the user does something else: the other menu can have unsaved changes.
        if (_current != null) return note('/$command is ready: close this menu and run it again', 'dim');
        _showList(command, m['list'] as Map);
      case 'list' when _openList?.command == m['command']:
        final (menu: _, :command, :list, :problem) = _openList!;
        _showList(command, m['list'] as Map? ?? list, problem: m['problem'] as String? ?? problem);
        if (m['text'] case final String text) {
          _showPage([if (hasMarkdownBlocks(text)) Markdown(text) else ..._lines(text)]);
        }
      case 'list_changed' when _openList?.command == m['command']:
      // After `/reload`, the new extension has the list.
      case 'loaded' when _openList != null:
        send({'type': 'list', 'command': _openList!.command});
      case 'commands' when _keysDue:
        _keysDue = false;
        _pickKey(commandsOf(m));
    }
  }

  /// [_list] while its menu is open.
  _CommandList? get _openList => identical(_current, _list?.menu) ? _list : null;

  /// Shows [list], the rows of /[command] as they are now. A key runs its action on the marked row, and the answer draws
  /// the list again. [problem] shows under the rows.
  void _showList(String command, Map<Object?, Object?> list, {String? problem}) {
    final actions = (list['actions'] as List).cast<Map<Object?, Object?>>();
    bool act(String? key, String id) {
      if (!actions.any((action) => action['key'] == key)) return false;
      update(() => _showList(command, list));
      send({'type': 'action', 'command': command, 'key': key, 'row': id});
      return true;
    }

    final menu = Picker(
      key: ValueKey('list $command'),
      title: '${list['title']}',
      keys: [for (final action in actions) '${action['key']} ${action['label']}', 'esc closes'].join(' · '),
      empty: '${list['empty'] ?? 'nothing to show'}',
      problem: problem,
      items: [
        for (final row in (list['rows'] as List).cast<Map<Object?, Object?>>())
          PickerItem.row(id: '${row['id']}', row: row, group: row['group'] as String?),
      ],
      onSelect: (id) => act('enter', id),
      onItemKey: (event, id) => act(Keymap.nameOf(event), id),
      confirm: (event, id) {
        final key = Keymap.nameOf(event);
        final action = actions.where((action) => action['key'] == key && action['confirm'] == true).firstOrNull;
        if (action == null) return null;
        final row = (list['rows'] as List).cast<Map<Object?, Object?>>().firstWhere((row) => row['id'] == id);
        return ['${action['label']}', ?row['label']].join(': ');
      },
      onKey: _scrollPage,
      onClose: _close,
    );
    _current = menu;
    _list = (menu: menu, command: command, list: list, problem: problem);
  }

  /// Shows [parts] in place of the transcript, from the top.
  void _showPage(List<Component> parts) {
    _page = LongColumn(children: parts);
    pageScroll.jumpTo(0);
  }

  static List<Component> _lines(String text) => [for (final line in text.split('\n')) Text(line)];

  /// Scrolls the page, when one shows, by a key that a picker does not use.
  bool _scrollPage(KeyboardEvent event) {
    if (_page == null) return false;
    switch (event.logicalKey) {
      case LogicalKey.pageUp:
        pageScroll.pageUp();
      case LogicalKey.pageDown:
        pageScroll.pageDown();
      default:
        return false;
    }
    return true;
  }

  /// Opens the picker of the sessions in a `sessions` message, as a tree. Enter on the current one only closes it.
  void _pickSession(List<Object?> sessions) {
    final rows = sessionRows([
      for (final s in sessions.cast<Map>())
        (
          id: '${s['id']}',
          label: '${s['label']}',
          ts: s['ts'] as String?,
          parent: s['parent'] as String?,
          kind: s['kind'] as String?,
        ),
    ]);
    final current = '${session()['id']}';
    final others = rows.where((row) => row.$1.id != current);
    if (others.isEmpty) return note('no other session in this directory', 'dim');
    String time(Object? ts) => DateTime.tryParse('$ts')?.toLocal().toString().substring(0, 16) ?? '';
    _current = Picker(
      title: 'resume a session',
      initial: others.first.$1.id,
      // A session without a prompt is not in the list.
      current: others.length < rows.length ? current : null,
      items: [
        for (final (s, lines) in rows)
          PickerItem.parts(id: s.id, lines: lines, parts: _sessionLabel(s), detail: time(s.ts)),
      ],
      onSelect: (id) {
        _close();
        if (id != current) send({'type': 'command', 'name': 'resume', 'args': id});
      },
      onClose: _close,
    );
  }

  /// The label of [s], with what it is to its parent. `/fork` put that into the name of a fork too.
  static List<LabelPart> _sessionLabel(SessionNode s) => switch (s.kind) {
    'fork' => [('fork: ', 'accent'), (s.label.replaceFirst(RegExp(r' \(fork\)$'), ''), null)],
    'subagent' => [('subagent: ', 'info'), (s.label, null)],
    _ => [(s.label, null)],
  };

  /// The word at the model or level of a new den, for the eye and the filter.
  static const _default = 'default';

  /// Opens the menu of [show] at once, and asks for the models: each `models` message draws it again.
  void _openModels(_ShowModels show) {
    show(const [], 'the models');
    _showModels = show;
    _modelPicker = _current;
    send({'type': 'models'});
  }

  static String _modelId(Map<Object?, Object?> m) =>
      m['model'] == null ? '${m['provider']}' : '${m['provider']}/${m['model']}';

  static String _aboutModel(Map<Object?, Object?> m) =>
      [?m['name'] as String?, if (m['context_window'] case final int window) formatTokens(window)].join(' · ');

  /// The groups that a router puts its models into, such as `router/cx/` for the model `cx/gpt-6`, with how many
  /// [models] each has.
  static Map<String, int> _modelGroups(List<Map<Object?, Object?>> models) {
    final groups = <String, int>{};
    for (final m in models) {
      final [group, ...rest] = '${m['model'] ?? ''}'.split('/');
      if (rest.isNotEmpty) groups.update('${m['provider']}/$group/', (count) => count + 1, ifAbsent: () => 1);
    }
    return groups;
  }

  /// Opens the picker of [models], as `provider/model`. A selection switches from the next turn.
  void _pickModel(List<Map<Object?, Object?>> models, String? loading) {
    final byId = {for (final m in models) _modelId(m): m};
    final now = session();
    String detail(String id, Map m) => [
      if (_aboutModel(m) case final about when about.isNotEmpty) about,
      if (id == now['default_model']) _default,
    ].join(' · ');
    _current = Picker(
      key: const ValueKey('models'),
      title: 'switch the model',
      current: now['provider'] == null ? null : _modelId(now),
      loading: loading,
      items: [
        for (final MapEntry(key: id, value: m) in byId.entries) PickerItem(id: id, label: id, detail: detail(id, m)),
      ],
      onSelect: (id) {
        _close();
        send({'type': 'model', 'provider': byId[id]!['provider'], 'model': byId[id]!['model']});
      },
      onClose: _close,
    );
  }

  /// The thinking levels, in the order of the `session` message.
  List<String> get _levels => [for (final level in session()['levels'] as List? ?? const []) '$level'];

  void setLevel(String level) => send({'type': 'level', 'level': level});

  /// Sets the level after the current one; after the last comes the first.
  void nextLevel() {
    final levels = _levels;
    if (levels.isEmpty) return;
    setLevel(levels[(levels.indexOf('${session()['level']}') + 1) % levels.length]);
  }

  /// Opens the picker of the thinking levels, on the current one.
  void _pickLevel() {
    _current = Picker(
      title: 'thinking level',
      initial: '${session()['level']}',
      current: '${session()['level']}',
      items: [
        for (final level in _levels)
          PickerItem(id: level, label: level, detail: level == session()['default_level'] ? _default : null),
      ],
      onSelect: (level) {
        _close();
        setLevel(level);
      },
      onClose: _close,
    );
  }

  void _setTheme(String name) {
    // The user can have added a file.
    themes.load();
    if (themes[name] == null) return note('error: no theme is named $name; /theme shows the list', 'bad');
    send({
      'type': 'settings',
      'set': [
        {'extension': 'den', 'key': 'theme', 'value': name},
      ],
    });
  }

  List<PickerItem> get _themeItems => [
    for (final name in themes.names) PickerItem(id: name, label: name, detail: themes.about(name)),
  ];

  /// Opens the picker of the themes, on the current one. The screen shows the marked one at once.
  void _pickTheme() {
    // The user can have changed a file.
    themes.load();
    for (final problem in themes.problems) {
      note('warning: $problem', 'warning');
    }
    _markedTheme = null;
    _current = _themePicker = Picker(
      title: 'theme',
      keys: 'enter takes it · esc goes back',
      labelWidth: themes.names.fold<int>(0, (longest, name) => max(longest, name.length)),
      initial: theme(),
      current: theme(),
      items: _themeItems,
      onMark: (name) => update(() => _markedTheme = name),
      onSelect: (name) {
        _close();
        _setTheme(name);
      },
      onClose: _close,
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
    _current = Picker(
      title: 'extensions',
      keys: 'enter turns on or off · esc saves',
      labelWidth: '[x] '.length + longestName,
      items: [
        for (final e in all)
          PickerItem(id: '${e['name']}', label: '${on(e) ? '[x]' : '[ ]'} ${e['name']}', detail: detail(e)),
      ],
      onSelect: (id) {
        final extension = byName[id]!;
        if (extension['flag'] != null) return;
        final next = {...changes, id: !on(extension)};
        if (next[id] == extension['enabled']) next.remove(id);
        update(() => _pickExtensions(extensions, next));
      },
      onClose: () {
        update(() => _current = null);
        if (changes.isNotEmpty) send({'type': 'extensions', 'set': changes});
      },
    );
  }

  /// Opens the picker of the items of the screen. Enter shows or hides the marked one, Alt+Up and Alt+Down move it in
  /// its part; the screen follows at once, and Esc saves. The last group has the motion and the icons. [changed]: the options
  /// that the user changed since it opened.
  void _pickItem(List<WidgetPlace> places, [Map<String, Object?> changed = const {}]) {
    _changedOptions = changed;
    final byId = {for (final item in items()) item.id: item};
    void change(List<WidgetPlace> next, [Map<String, Object?> option = const {}]) => update(() {
      board.places = next;
      _pickItem(next, {...changed, ...option});
    });
    String title(String id) => byId[id]?.title ?? ScreenItem.nameOf(id);
    String detail(String id) {
      final item = byId[id];
      return [
        ?item?.detail,
        if (item == null && ScreenItem.partOf(id) == ItemPart.info)
          '${id.split('/').first} · its extension is off'
        else if (item == null || item.empty)
          'nothing to show now',
      ].join(' · ');
    }

    const look = 'Look';
    final shown = {...options, ...changed};
    final motion = Motion.named(shown['motion']);
    final icons = shown['icons'] == true;
    final longest = places.fold(0, (longest, place) => max(longest, title(place.id).length));
    _current = _itemPicker = Picker(
      title: 'widgets',
      keys: 'enter shows or hides · alt+↑↓ moves · esc saves',
      labelWidth: '[x] '.length + longest,
      items: [
        for (final place in places)
          PickerItem(
            id: place.id,
            label: '${place.visible ? '[x]' : '[ ]'} ${title(place.id)}',
            detail: detail(place.id),
            group: ScreenItem.partOf(place.id).title,
          ),
        PickerItem(id: 'motion', label: '    Motion', detail: '${motion.name} · enter changes it', group: look),
        PickerItem(id: 'icons', label: '${icons ? '[x]' : '[ ]'} Icons', detail: 'needs a nerd font', group: look),
      ],
      onSelect: (id) {
        change(
          [for (final place in places) place.id == id ? (id: id, visible: !place.visible) : place],
          {
            if (id == 'icons') 'icons': !icons,
            if (id == 'motion') 'motion': Motion.values[(motion.index + 1) % Motion.values.length].name,
          },
        );
      },
      onMove: (id, step) {
        final at = places.indexWhere((place) => place.id == id);
        if (at < 0 || at + step >= places.length) return false;
        if (ScreenItem.partOf(places[at + step].id) != ScreenItem.partOf(id)) return false;
        change(
          [...places]
            ..removeAt(at)
            ..insert(at + step, places[at]),
        );
        return true;
      },
      onClose: () {
        final set = [
          for (final MapEntry(:key, :value) in changed.entries)
            if (value != options[key]) {'extension': 'den', 'key': key, 'value': value},
        ];
        // The screen keeps them until the `theme` message, which has what the core saved.
        options.addAll(changed);
        _close();
        send({'type': 'widgets', 'set': widgetPlacesJson(places)});
        if (set.isNotEmpty) send({'type': 'settings', 'set': set});
      },
    );
  }

  /// Opens the picker of the parts in a `context` message. Enter shows the
  /// text of the marked one in place of the transcript, rendered. Enter again shows it as the model gets it, because
  /// rendered Markdown leaves out signs.
  void _showContext(Map<String, Object?> m) {
    final parts = (m['parts'] as List).cast<Map>();
    final meter = m['meter'] as Map;
    final all = parts.fold<int>(0, (sum, p) => sum + (p['tokens'] as int));
    // The end of a long path tells more. The page of the part has the whole title.
    final labels = [for (final p in parts) cutText('${p['title']}', 50, keepEnd: true)];
    final longest = labels.map(textWidth).fold(0, max);
    // The part that shows rendered.
    String? rendered;
    _current = Picker(
      title: [
        'context',
        if (m['sent'] == true)
          '${formatTokens(meter['used'] as int)} of ${formatTokens(meter['limit'] as int)} tokens, the parts are estimates'
        else
          'before the first turn; extensions such as memory can add more',
      ].join(' · '),
      keys: 'enter shows, again: the exact text · esc closes',
      labelWidth: longest,
      items: [
        for (final (i, p) in parts.indexed)
          PickerItem(
            id: '$i',
            label: labels[i],
            detail:
                '${formatTokens(p['tokens'] as int).padLeft(5)}  '
                '${(100 * (p['tokens'] as int) / max(1, all)).round().toString().padLeft(3)}%',
          ),
      ],
      onSelect: (id) => update(() {
        final part = parts[int.parse(id)];
        final text = '${part['text']}';
        rendered = rendered == id ? null : id;
        _showPage([
          Text('${part['title']}', style: const TextStyle(fontWeight: FontWeight.bold)),
          const Text(''),
          if (part['plain'] == true)
            ..._lines(text)
          else if (rendered != null && hasMarkdownBlocks(text))
            Markdown(separateTags(text))
          else
            SourceText(text, language: markdownFile, onBand: false),
        ]);
      }),
      onKey: _scrollPage,
      onClose: _close,
    );
  }

  /// The first line of a node of the `tree` message, after what it is. [_entryLabel] says who wrote a prompt or a
  /// reply.
  String _entryText(Map<Object?, Object?> node) {
    final text = '${node['text']}'.split('\n').first;
    return switch (node['kind']) {
      'tool' => '${node['tool']} ${callArgument('${node['tool']}', _decoded(text), toolFacts())}',
      'compact' => 'compacted: $text',
      'branch' => 'summary of a branch: $text',
      'note' => '▸ $text',
      _ => text,
    };
  }

  /// The label of [node]: the conversation names who wrote it, and all else is dim. [prefix] are the lines of the tree.
  static List<LabelPart> _entryLabel(TreeNode node, String prefix) => [
    (prefix, null),
    ...switch (node.kind) {
      'prompt' => [('user: ', 'accent'), (node.text, null)],
      'reply' => [('assistant: ', 'good'), (node.text, null)],
      _ => [(node.text, 'dim')],
    },
  ];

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
    if (nodes.isEmpty) return note('the session has no entries yet', 'dim');
    _current = Picker(
      key: ValueKey('tree ${filter.name} $marked'),
      title: 'tree · ${filter.label} (ctrl+o changes)',
      keys: 'enter goes there · esc closes',
      labelWidth: 0,
      initial: marked ?? here,
      items: [
        for (final (node, prefix) in rows)
          PickerItem.parts(id: node.id, parts: _entryLabel(node, prefix), detail: node.id == here ? '← here' : null),
      ],
      onKey: (event) {
        if (!event.matches(LogicalKey.keyO, ctrl: true)) return false;
        final next = TreeFilter.values[(filter.index + 1) % TreeFilter.values.length];
        update(() => _pickEntry(nodes, leaf, filter: next));
        return true;
      },
      onSelect: (id) {
        if (id == leaf && nodes.any((n) => n.id == id && n.kind != 'prompt')) return _close();
        update(
          () => _current = Picker(
            key: const ValueKey('summary'),
            title: 'the branch you leave stays in the tree',
            keys: 'enter goes there · esc goes back',
            items: [
              PickerItem(id: 'no', label: 'Go there'),
              PickerItem(id: 'yes', label: 'Go there, and give the model a summary of what I leave'),
            ],
            onSelect: (answer) {
              update(() => _current = null);
              send({'type': 'tree', 'go': id, 'summarize': answer == 'yes'});
            },
            onClose: () => update(() => _pickEntry(nodes, leaf, filter: filter, marked: id)),
          ),
        );
      },
      onClose: _close,
    );
  }

  /// What each extension in `/settings` does, by name.
  Map<Object?, Object?> _descriptions = const {};

  /// Opens the picker of the options. With [marked], a position in [settings], it shows the
  /// options of the same owner and starts on that one; else one row for each owner, and typing
  /// finds the options of all. Enter changes an option: it flips a `bool`, and opens a list or a
  /// line for the others, and den saves each change at once. Esc goes back to the owners, and from there applies all
  /// [changes] (by position) together, because an option of an extension needs a reload. [from]: the owner to start on.
  void _pickSetting(List<_Setting> settings, {Map<int, Object?> changes = const {}, int? marked, String? from}) {
    Object? now(int i) => changes.containsKey(i) ? changes[i] : settings[i].value;
    String shown(int i) => switch (now(i)) {
      true => 'on',
      false => 'off',
      '' => '(not set)',
      final List<Object?> off => [
        '${settings[i].option.choices.where((name) => !off.contains(name)).length} on',
        if (off.isNotEmpty) '${off.length} off',
      ].join(', '),
      final Map<Object?, Object?> tools when settings[i].option.type == 'tools' => switch (tools.keys.where(
        (name) => tools[name] == true,
      )) {
        final on when on.isEmpty => 'none',
        final on => on.join(', '),
      },
      final Map<Object?, Object?> numbers => switch (_numbersToShow(settings[i].option, numbers)) {
        final shown when shown.isEmpty => '(not set)',
        final shown => [for (final e in shown.entries) '${e.key} ${e.value}'].join(', '),
      },
      final value => '$value',
    };
    void open(int i, [Map<int, Object?>? next]) =>
        update(() => _pickSetting(settings, changes: next ?? changes, marked: i));
    void change(int i, Object? value) => open(i, _change(settings, changes, i, value));
    void choose(int i, List<PickerItem> items, {String? loading}) => update(
      () => _current = Picker(
        key: const ValueKey('choice'),
        title: settings[i].option.label,
        keys: 'enter takes it · esc goes back',
        initial: '${now(i)}',
        current: '${now(i)}',
        loading: loading,
        items: items,
        onSelect: (id) => change(i, id),
        onClose: () => open(i),
      ),
    );

    bool hasSecret(int i) => settings[i].option.type == 'secret' && now(i) != false && now(i) != '';

    PickerItem row(int i, String label) {
      final option = settings[i].option;
      final value = option.type != 'secret'
          ? shown(i)
          : hasSecret(i)
          ? 'set'
          : 'not set';
      return PickerItem(id: '$i', label: label, detail: [value, ?option.description].join(' · '));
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
              PickerItem(
                id: groupId(key),
                label: key,
                detail: _descriptions[key] as String? ?? (value.length == 1 ? '1 option' : '${value.length} options'),
              ),
          ];
    final deeper = [
      if (owner == null)
        for (final (i, s) in settings.indexed) row(i, '${s.owner} · ${s.option.label}'),
    ];
    _current = Picker(
      key: ValueKey('settings $owner'),
      title: ['settings', ?owner].join(' · '),
      keys: owner == null
          ? [
              'enter opens',
              if (settings.indexed.any((s) => hasSecret(s.$1))) '$_deleteKeys a key',
              'esc closes',
            ].join(' · ')
          : ['enter changes', if (groups[owner]!.any(hasSecret)) _deleteKeys, 'esc goes back'].join(' · '),
      labelWidth: items.fold<int>(0, (longest, item) => max(longest, item.label.length)),
      initial: marked != null ? '$marked' : groupId(from ?? ''),
      items: items,
      deeper: deeper,
      confirm: (event, id) {
        final i = int.tryParse(id);
        return _deletes(event) && i != null && hasSecret(i) ? 'removes ${settings[i].option.label}' : null;
      },
      refuse: (event, id) {
        final i = int.tryParse(id);
        if (!_deletes(event) || i != null && hasSecret(i)) return null;
        return i != null && settings[i].option.type == 'secret'
            ? 'nothing to remove: ${settings[i].option.label} is not set'
            : 'nothing to remove: here, ctrl+d only removes a stored key or token';
      },
      onItemKey: (event, id) {
        final i = int.tryParse(id);
        if (!_deletes(event) || i == null || !hasSecret(i)) return false;
        change(i, '');
        return true;
      },
      onSelect: (id) {
        final group = groups.entries.where((g) => groupId(g.key) == id).firstOrNull;
        if (group != null) return open(group.value.first);
        final i = int.parse(id);
        final option = settings[i].option;
        switch (option.type) {
          case 'bool':
            change(i, now(i) != true);
          case 'choice':
            choose(i, [for (final c in option.choices) PickerItem(id: c, label: c)]);
          case 'list' || 'tools':
            update(() => _pickNames(settings, changes, i));
          case 'numbers':
            update(() => _pickNumbers(settings, changes, i));
          case 'theme':
            choose(i, _themeItems);
          case 'model':
            _openModels((models, loading) {
              // The value of now comes before the lists, so the mark can start on it.
              final ids = {
                lastUsed,
                '${now(i)}',
                for (final m in models)
                  if (m['model'] != null) '${m['provider']}/${m['model']}',
              };
              choose(i, [for (final id in ids) PickerItem(id: id, label: id)], loading: loading);
            });
          default:
            final number = option.type == 'number';
            final secret = option.type == 'secret';
            Object? parse(String text) => number ? int.tryParse(text) : text;
            update(
              () => _current = LineInput(
                title: [
                  option.label,
                  if (secret && hasSecret(i)) 'empty keeps the old one',
                  ?option.description,
                ].join(' · '),
                text: secret ? '' : '${now(i)}',
                hidden: secret,
                check: (text) => option.accepts(parse(text)) ? null : _numberPlease(option),
                onSubmit: (text) => secret && text.isEmpty ? open(i) : change(i, parse(text)),
                onClose: () => open(i),
              ),
            );
        }
      },
      onClose: () {
        if (owner != null) return update(() => _pickSetting(settings, changes: changes, from: owner));
        update(() => _current = null);
        if (changes.isEmpty) return;
        send({
          'type': 'settings',
          'set': [for (final MapEntry(key: i, :value) in changes.entries) _setTo(settings[i], value)],
        });
      },
    );
  }

  static Map<String, Object?> _setTo(_Setting setting, Object? value) => {
    'extension': setting.owner,
    'key': setting.option.key,
    'value': value,
  };

  /// Saves [value] for the option at [i], and returns [changes] with it.
  Map<int, Object?> _change(List<_Setting> settings, Map<int, Object?> changes, int i, Object? value) {
    send({
      'type': 'settings',
      'set': [_setTo(settings[i], value)],
      'apply': false,
    });
    return {...changes, i: value};
  }

  String _numberPlease(Option option) =>
      'a whole number${option.min == null ? '' : ' from ${option.min}'}'
      '${option.max == null ? '' : ' to ${option.max}'}, please';

  static const _deleteKeys = 'ctrl+d removes';

  static bool _deletes(KeyboardEvent event) => event.matches(LogicalKey.keyD, ctrl: true);

  /// What shows at a [name] that is saved for [option] but is none of its choices; null when nothing is wrong.
  static String? _missing(Option option, String name) => switch (option.from) {
    _ when option.choices.contains(name) => null,
    // In numbers, a provider can go on with a model or a group of models.
    'providers' =>
      option.type == 'numbers' && option.choices.contains(name.split('/').first) ? null : 'provider not loaded',
    'extensions' => 'extension not installed',
    _ when option.type == 'tools' => 'tool not loaded',
    // Without choices, den does not know which names are right.
    _ => option.type == 'numbers' && option.choices.isEmpty ? null : 'not available now',
  };

  /// [numbers] without the defaults that the user did not change and cannot use now, such as that of a provider that is
  /// not loaded: nobody typed those names.
  static Map<String, Object?> _numbersToShow(Option option, Map<Object?, Object?> numbers) => {
    for (final MapEntry(key: name as String, value: number) in numbers.entries)
      if (_missing(option, name) == null || (option.byDefault as Map)[name] != number) name: number,
  };

  /// The choices of an option, then the other [names], each part in the order of the alphabet.
  List<String> _rowNames(Option option, Iterable<Object?> names) {
    final others = {...names.cast<String>()}.difference(option.choices.toSet());
    return [...option.choices.toList()..sort(), ...others.toList()..sort()];
  }

  /// Opens the checklist of the `list` or the `tools` at [i] of [settings]: Enter turns the marked name on or off, and
  /// Esc goes back. A saved name that is not among the choices shows in the color of a warning. Nothing but a delete is
  /// left to do with it, so Enter does that too.
  void _pickNames(List<_Setting> settings, Map<int, Object?> changes, int i) {
    final (owner: _, :option, value: saved) = settings[i];
    final value = changes[i] ?? saved;
    final names = _rowNames(option, value is Map ? value.keys : value as List);
    bool isOn(String name) => value is Map ? value[name] == true : !(value as List).contains(name);
    PickerItem row(String name) {
      final missing = _missing(option, name);
      final color = missing != null
          ? 'warning'
          : isOn(name)
          ? null
          : 'dim';
      return PickerItem.parts(id: name, parts: [('${isOn(name) ? '[x]' : '[ ]'} $name', color)], detail: missing);
    }

    bool isMissing(String name) => _missing(option, name) != null;
    void toggle(String name) {
      final next = switch (value) {
        final Map<Object?, Object?> tools when isMissing(name) => {...tools}..remove(name),
        final Map<Object?, Object?> tools => {...tools, name: !isOn(name)},
        final off as List<Object?> => isOn(name) ? [...off, name] : [...off.where((other) => other != name)],
      };
      update(() => _pickNames(settings, _change(settings, changes, i, next), i));
    }

    _current = Picker(
      key: const ValueKey('names'),
      title: option.label,
      keys: ['enter turns on or off', if (names.any(isMissing)) _deleteKeys, 'esc goes back'].join(' · '),
      labelWidth: '[x] '.length + names.fold(0, (longest, name) => max(longest, name.length)),
      empty: 'nothing to turn on or off',
      items: [for (final name in names) row(name)],
      confirm: (event, name) =>
          isMissing(name) && (_deletes(event) || event.logicalKey == LogicalKey.enter) ? 'removes $name' : null,
      refuse: (event, name) => _deletes(event) && !isMissing(name)
          ? 'cannot remove $name, because it is available: enter turns it on or off'
          : null,
      onItemKey: (event, name) {
        if (!_deletes(event) || !isMissing(name)) return false;
        toggle(name);
        return true;
      },
      onSelect: toggle,
      onClose: () => update(() => _pickSetting(settings, changes: changes, marked: i)),
    );
  }

  /// Opens the names of the `numbers` at [i] of [settings], on [marked]: Enter changes the number of a name, Ctrl+D
  /// removes it, and Esc goes back. The last row adds a name.
  void _pickNumbers(List<_Setting> settings, Map<int, Object?> changes, int i, {String? marked}) {
    final (owner: _, :option, value: saved) = settings[i];
    final numbers = ((changes[i] ?? saved) as Map).cast<String, Object?>();
    final names = _rowNames(option, _numbersToShow(option, numbers).keys);
    final ofProviders = option.from == 'providers';
    // A space keeps the last row apart from a name.
    const add = ' add';
    void back({String? marked}) => update(() => _pickNumbers(settings, changes, i, marked: marked));
    void change(Map<String, Object?> next, {String? marked}) =>
        update(() => _pickNumbers(settings, _change(settings, changes, i, next), i, marked: marked));

    void ask(String name) => update(
      () => _current = LineInput(
        key: const ValueKey('number'),
        title: [name, ?option.description].join(' · '),
        text: '${numbers[name] ?? ''}',
        check: (text) => option.accepts({name: int.tryParse(text)}) ? null : _numberPlease(option),
        onSubmit: (text) => change({...numbers, name: int.parse(text)}, marked: name),
        onClose: () => back(marked: name),
      ),
    );
    void askName() => update(
      () => _current = LineInput(
        key: const ValueKey('name'),
        title: 'the new name',
        text: '',
        check: (text) => text.trim().isEmpty ? 'a name, please' : null,
        onSubmit: (text) => ask(text.trim()),
        onClose: () => back(marked: add),
      ),
    );
    void pickModels() => _openModels(
      (models, loading) => update(
        () => _current = Picker(
          key: const ValueKey('add models'),
          title: 'add models',
          keys: 'enter takes it · esc goes back',
          loading: loading,
          empty: 'no models',
          items: [
            for (final MapEntry(key: group, value: count) in _modelGroups(models).entries)
              PickerItem(id: group, label: group, detail: count == 1 ? 'its 1 model' : 'all $count models'),
            for (final m in models)
              if (m['model'] != null) PickerItem(id: _modelId(m), label: _modelId(m), detail: _aboutModel(m)),
          ],
          onSelect: ask,
          onClose: () => back(marked: add),
        ),
      ),
    );

    _current = Picker(
      key: const ValueKey('numbers'),
      title: option.label,
      keys: ['enter changes', if (names.any(numbers.containsKey)) _deleteKeys, 'esc goes back'].join(' · '),
      labelWidth: names.fold<int>(0, (longest, name) => max(longest, name.length)),
      initial: marked,
      items: [
        for (final name in names)
          PickerItem.parts(
            id: name,
            parts: [(name, _missing(option, name) == null ? null : 'warning')],
            detail: ['${numbers[name] ?? 'not set'}', ?_missing(option, name)].join(' · '),
          ),
        PickerItem(id: add, label: ofProviders ? '+ add models' : '+ add a name'),
      ],
      confirm: (event, name) => _deletes(event) && numbers.containsKey(name) ? 'removes the number of $name' : null,
      refuse: (event, name) {
        if (!_deletes(event) || numbers.containsKey(name)) return null;
        if (name == add) return 'nothing to remove: this row adds a name';
        final reason = ofProviders ? 'the provider is loaded' : 'den knows the name';
        return 'nothing to remove: $name has no number. Its row stays, because $reason';
      },
      onItemKey: (event, name) {
        if (!_deletes(event) || !numbers.containsKey(name)) return false;
        change({...numbers}..remove(name));
        return true;
      },
      onSelect: (id) {
        if (id != add) return ask(id);
        ofProviders ? pickModels() : askName();
      },
      onClose: () => update(() => _pickSetting(settings, changes: changes, marked: i)),
    );
  }

  /// Opens the picker of the key bindings: the actions, then the [commands].
  /// Enter waits for the new key of the marked one, and each change is saved at once.
  void _pickKey(List<Command> commands, [int marked = 0]) {
    final all = <KeyAction>[
      ...keymap.actions,
      for (final c in commands) (id: '/${c.name}', description: c.description ?? '', keys: const []),
    ];
    String name(KeyAction a) => a.id.startsWith('/') ? a.id : a.description;
    String keys(KeyAction a) => keymap.keysOf(a.id).join(', ');
    final longest = keymap.actions.fold(0, (longest, a) => max(longest, a.description.length));
    void change(int i, void Function() save) {
      String? failure;
      try {
        save();
      } catch (e) {
        failure = '$e';
      }
      update(() {
        if (failure != null) note('error: /keys: $failure', 'bad');
        _pickKey(commands, i);
      });
    }

    void ask(int i, [String? problem]) {
      final action = all[i];
      final now = keys(action);
      _current = KeyInput(
        title: [
          ?problem,
          '${name(action)}${now.isEmpty ? '' : ' ($now)'}: press the new key',
          'backspace: no key',
          'delete: the default',
          'esc goes back',
        ].join(' · '),
        onKey: (event) {
          final key = Keymap.nameOf(event);
          if (key == 'backspace') return change(i, () => keymap.set(action.id, null));
          if (key == 'delete') return change(i, () => keymap.reset(action.id));
          final wrong = Keymap.problem(key);
          if (wrong != null) return update(() => ask(i, '${key ?? 'that'} $wrong'));
          change(i, () => keymap.set(action.id, key));
        },
        onClose: () => update(() => _pickKey(commands, i)),
      );
    }

    _current = Picker(
      key: const ValueKey('keys'),
      title: 'keys',
      keys: 'enter changes · esc closes',
      labelWidth: longest,
      initial: '$marked',
      items: [
        for (final (i, a) in all.indexed)
          PickerItem(
            id: '$i',
            label: name(a),
            detail: [keys(a).isEmpty ? '-' : keys(a), if (a.id.startsWith('/')) a.description else a.id].join(' · '),
          ),
      ],
      onSelect: (id) => update(() => ask(int.parse(id))),
      onClose: _close,
    );
  }
}
