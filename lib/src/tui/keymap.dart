import 'dart:convert';
import 'dart:io';

import 'package:nocterm/nocterm.dart' show KeyboardEvent, LogicalKey;

import '../core/settings.dart' show replaceJson, schemaUrl;
import 'backend.dart' show DenBackend;

/// Something a key can do. [id] is the name in `keybindings.json`: pi's id
/// where pi has the same action. An id that starts with `/` runs that command.
typedef KeyAction = ({String id, String description, List<String> keys});

/// The actions of the TUI with their default keys.
const keyActions = <KeyAction>[
  (id: 'app.interrupt', description: 'Cancel the running turn', keys: ['escape']),
  (id: 'app.exit', description: 'Exit, when the input is empty', keys: ['ctrl+d']),
  (id: 'app.session.new', description: 'Start a new session', keys: []),
  (id: 'app.session.resume', description: 'Continue another session', keys: []),
  (id: 'app.session.tree', description: 'Go to another point of this session', keys: []),
  (id: 'app.session.fork', description: 'Go on in a copy of this session', keys: []),
  (id: 'app.model.select', description: 'Switch the model', keys: []),
  (id: 'app.thinking.cycle', description: 'Next thinking level', keys: ['shift+tab']),
  (id: 'app.thinking.toggle', description: 'Open or close all thinking', keys: ['ctrl+t']),
  (id: 'app.tools.expand', description: 'Open or close all tool calls and thinking', keys: ['ctrl+o']),
  (id: 'app.message.dequeue', description: 'Take back the last queued prompt to edit it', keys: ['alt+up']),
  (id: 'app.form.answer', description: 'Answer the questions that wait, or set them aside', keys: ['alt+a']),
  (id: 'app.draft.save', description: 'Save the draft of the prompt now', keys: ['alt+s']),
  (id: 'app.widgets.toggle', description: 'Show or hide the widgets', keys: ['ctrl+p']),
  (id: 'tui.altScreen.pageUp', description: 'Scroll up by a page', keys: ['pageup']),
  (id: 'tui.altScreen.pageDown', description: 'Scroll down by a page', keys: ['pagedown']),
  (id: 'tui.altScreen.previousPrompt', description: 'Scroll to the prompt before', keys: ['ctrl+up']),
  (id: 'tui.altScreen.nextPrompt', description: 'Scroll to the next prompt', keys: ['ctrl+down']),
  (id: 'tui.altScreen.top', description: 'Go to the oldest text', keys: ['ctrl+home']),
  (id: 'tui.altScreen.bottom', description: 'Go to the newest text', keys: ['ctrl+end']),
  (id: 'tui.editor.cursorWordLeft', description: 'Move a word left', keys: ['alt+left', 'ctrl+left', 'alt+b']),
  (id: 'tui.editor.cursorWordRight', description: 'Move a word right', keys: ['alt+right', 'ctrl+right', 'alt+f']),
  (id: 'tui.editor.cursorLineStart', description: 'Go to the start of the line', keys: ['home', 'ctrl+a']),
  (id: 'tui.editor.cursorLineEnd', description: 'Go to the end of the line', keys: ['end', 'ctrl+e']),
  (
    id: 'tui.editor.deleteWordBackward',
    description: 'Delete the word before the cursor',
    keys: ['ctrl+w', 'alt+backspace', 'ctrl+backspace'],
  ),
  (id: 'tui.editor.deleteWordForward', description: 'Delete the word after the cursor', keys: ['alt+d']),
  (id: 'tui.editor.deleteToLineStart', description: 'Delete to the start of the line', keys: ['ctrl+u']),
  (id: 'tui.editor.deleteToLineEnd', description: 'Delete to the end of the line', keys: ['ctrl+k']),
];

/// Which key does what: `<data dir>/keybindings.json` over the defaults. The
/// file has pi's format, `{"<action>": "<key>" or ["<key>", ...]}`; an empty
/// list leaves an action without a key. A key of the user wins over a default,
/// and a default of den over one of an extension. Ctrl+C is not in it: it
/// always clears the input and then exits.
class Keymap {
  Keymap._(this._file) {
    load();
  }

  Keymap.open(String dataDir) : this._(File('$dataDir${Platform.pathSeparator}keybindings.json'));
  Keymap.memory() : this._(null);

  final File? _file;

  /// All of the file, with what den does not know.
  Map<String, Object?> _json = {};

  /// The keys of the user by action, normalized.
  final _user = <String, List<String>>{};

  /// The actions of extensions.
  List<KeyAction> extensions = const [];

  /// What is wrong in the file, for the user.
  final problems = <String>[];

  List<KeyAction> get actions => [...keyActions, ...extensions];

  /// Reads the file again.
  void load() {
    _user.clear();
    problems.clear();
    _json = {};
    final file = _file;
    if (file == null) return;
    if (!file.existsSync()) {
      _json = {r'$schema': schemaUrl('keybindings')};
      return;
    }
    try {
      _json = (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    } catch (_) {
      problems.add('keybindings.json is not valid JSON; the default keys count');
      return;
    }
    for (final MapEntry(key: id, :value) in _json.entries) {
      if (id.startsWith(r'$')) continue;
      final names = value is String ? [value] : value;
      if (names is! List) {
        problems.add('keybindings.json: "$id" needs a key or a list of keys');
        continue;
      }
      final keys = <String>[];
      for (final name in names) {
        final key = normalize('$name');
        problem(key) == null ? keys.add(key!) : problems.add('keybindings.json: "$id": "$name" ${problem(key)}');
      }
      // Only wrong keys: the default stays.
      if (keys.isNotEmpty || names.isEmpty) _user[id] = keys;
    }
  }

  /// The ids in the file that no action has. Extensions must be known first.
  List<String> get unknown => [
    for (final id in _user.keys)
      if (!id.startsWith('/') && !actions.any((a) => a.id == id)) id,
  ];

  /// The action of [event], or null.
  String? actionOf(KeyboardEvent event) {
    final key = nameOf(event);
    if (key == null) return null;
    return _actionOf(key) ??
        // Ctrl+Shift+O is Ctrl+O, as in a terminal that cannot tell them apart.
        (key.startsWith('ctrl+') && key.contains('shift+') ? _actionOf(key.replaceFirst('shift+', '')) : null);
  }

  String? _actionOf(String key) {
    for (final MapEntry(key: id, value: keys) in _user.entries) {
      if (keys.contains(key) && (id.startsWith('/') || actions.any((a) => a.id == id))) return id;
    }
    return actions.where((a) => !_user.containsKey(a.id) && a.keys.contains(key)).firstOrNull?.id;
  }

  /// Whether the input must not get [event], which has no action: a default key
  /// that the user took away, or a letter with Ctrl or Alt, which Nocterm would
  /// type. The input itself has Ctrl+J, Ctrl+T, Ctrl+V and Ctrl+X.
  bool isIdle(KeyboardEvent event) {
    final key = nameOf(event);
    if (key == null || actionOf(event) != null) return false;
    return actions.any((a) => a.keys.contains(key)) ||
        RegExp(r'^(ctrl\+|alt\+)+(shift\+)?[a-z]$').hasMatch(key) && !RegExp(r'^ctrl\+[jtvx]$').hasMatch(key);
  }

  /// The keys that run the action [id] now.
  List<String> keysOf(String id) => [
    for (final key in _user[id] ?? actions.where((a) => a.id == id).firstOrNull?.keys ?? const <String>[])
      if (_actionOf(key) == id) key,
  ];

  /// Gives [id] only the key [key] (null: no key), takes it from every other
  /// action of the user, and saves.
  void set(String id, String? key) {
    for (final MapEntry(key: other, value: keys) in _user.entries.toList()) {
      if (other != id && keys.contains(key)) _put(other, [...keys]..remove(key));
    }
    _put(id, [?key]);
    _save();
  }

  /// Gives [id] its default keys again and saves.
  void reset(String id) {
    _user.remove(id);
    _json.remove(id);
    _save();
  }

  void _put(String id, List<String> keys) {
    // A command has no default key to turn off.
    if (keys.isEmpty && id.startsWith('/')) {
      _user.remove(id);
      _json.remove(id);
      return;
    }
    _user[id] = keys;
    _json[id] = keys.length == 1 ? keys.single : keys;
  }

  void _save() {
    if (_file case final file?) replaceJson(file, _json);
  }

  static final _names = {
    LogicalKey.escape: 'escape',
    LogicalKey.enter: 'enter',
    LogicalKey.tab: 'tab',
    LogicalKey.space: 'space',
    LogicalKey.backspace: 'backspace',
    LogicalKey.delete: 'delete',
    LogicalKey.insert: 'insert',
    LogicalKey.home: 'home',
    LogicalKey.end: 'end',
    DenBackend.ctrlHome: 'home',
    DenBackend.ctrlEnd: 'end',
    LogicalKey.pageUp: 'pageup',
    LogicalKey.pageDown: 'pagedown',
    LogicalKey.arrowUp: 'up',
    LogicalKey.arrowDown: 'down',
    LogicalKey.arrowLeft: 'left',
    LogicalKey.arrowRight: 'right',
    for (final (i, key) in [
      LogicalKey.f1, LogicalKey.f2, LogicalKey.f3, LogicalKey.f4, LogicalKey.f5, LogicalKey.f6, //
      LogicalKey.f7, LogicalKey.f8, LogicalKey.f9, LogicalKey.f10, LogicalKey.f11, LogicalKey.f12, //
    ].indexed)
      key: 'f${i + 1}',
  };

  /// The names of the keys that are no sign, for tool/schemas.dart.
  static Iterable<String> get keyNames => _names.values.toSet();

  static const _modifiers = ['ctrl', 'alt', 'shift', 'super'];

  /// [event] as a normalized key, such as `ctrl+alt+x`; null when it has no name.
  static String? nameOf(KeyboardEvent event) {
    // The id of a printable key is its character code.
    final id = event.logicalKey.keyId;
    final base = _names[event.logicalKey] ?? (id > 0x20 && id < 0x7f ? String.fromCharCode(id).toLowerCase() : null);
    if (base == null) return null;
    return [
      if (event.isControlPressed) 'ctrl',
      if (event.isAltPressed) 'alt',
      if (event.isShiftPressed) 'shift',
      if (event.isMetaPressed) 'super',
      base,
    ].join('+');
  }

  /// [name] in lower case with its modifiers in one order; null when it is no key.
  static String? normalize(String name) {
    final parts = name.trim().toLowerCase().split('+');
    // The key `+` itself: `ctrl++`.
    if (parts.length > 1 && parts.last.isEmpty) parts.replaceRange(parts.length - 2, parts.length, ['+']);
    final base = switch (parts.removeLast()) {
      'esc' => 'escape',
      'return' => 'enter',
      final other => other,
    };
    final known = _names.values.contains(base) || base.length == 1 && base.codeUnitAt(0) > 0x20;
    if (!known || !parts.every(_modifiers.contains)) return null;
    return [..._modifiers.where(parts.contains), base].join('+');
  }

  /// Why an action cannot take the normalized [key]; null when it can.
  static String? problem(String? key) {
    if (key == null) return 'is no key';
    if (key == 'ctrl+c') return 'stays with den: it clears the input and exits';
    final free = key.contains('ctrl+') || key.contains('alt+') || key.contains('super+');
    if (free ||
        key == 'shift+tab' ||
        RegExp(r'^(shift\+)?(f\d+|escape|home|end|pageup|pagedown|insert)$').hasMatch(key)) {
      return null;
    }
    return 'needs ctrl or alt: the input uses it';
  }
}
