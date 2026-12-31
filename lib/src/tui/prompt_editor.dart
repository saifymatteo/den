import 'dart:math' show max;

import 'package:nocterm/nocterm.dart';

import 'line.dart';
import 'menus.dart' show Command, commandsOf;
import 'picker.dart' show Picker;
import 'prompt_draft.dart';
import 'prompt_history.dart';
import 'theme.dart' show Palette;

/// The input: its text and cursor, the prompts sent before, and the popup
/// that completes a `/command`.
///
/// Changes from a key go through [update]. [replace] and [takeCommands]
/// change the state at once: call them inside a `setState`.
class PromptEditor {
  PromptEditor({
    required this.history,
    required this.draft,
    required this.update,
    required this.onSubmit,
    required this.onCommandsNeeded,
  }) {
    _input.addListener(() => draft.typed(text));
  }

  final PromptHistory history;

  /// Gets each change of the text.
  final PromptDraft draft;

  /// Runs a change of the state and draws the screen again.
  final void Function(void Function() change) update;

  /// Gets each sent prompt or command, trimmed and not empty.
  final void Function(String text) onSubmit;

  /// Called when the popup opens: the answer goes to [takeCommands].
  final void Function() onCommandsNeeded;

  final _input = TextEditingController();

  /// The `/command` before the cursor that the popup matches; null while it is closed.
  String? _query;

  /// The commands of the last `commands` message.
  List<Command> _commands = const [];

  /// The marked row of the popup.
  int _marked = 0;

  /// Tab was pressed before the `commands` answer came; the answer completes.
  bool _tabDue = false;

  /// The input text of the last change, to tell an edit from a cursor move.
  String _lastText = '';

  /// The input changed in this key press. Nocterm reports the new text with the
  /// cursor at its end, then once more when it puts the cursor in its place.
  bool _cursorDue = false;

  /// The index in [history] that the input shows; null while it shows the
  /// text of the user, which [_draft] keeps during browsing.
  int? _shown;
  String _draft = '';

  void dispose() => _input.dispose();

  String get text => _input.text;

  /// The text field. [onKey] gets each key first; true when it took it.
  Component field(bool Function(KeyboardEvent event) onKey) => TextField(
    controller: _input,
    focused: true,
    // No line limit: the input grows to show every line.
    maxLines: null,
    onChanged: _onEdit,
    onSubmitted: _submit,
    onKeyEvent: (event) {
      _cursorDue = false;
      return onKey(event);
    },
  );

  void _submit(String line) {
    final text = line.trim();
    if (text.isEmpty) return;
    clear();
    history.add(text);
    onSubmit(text);
  }

  /// Empties the input and ends the browsing of [history].
  void clear() {
    replace('');
    _shown = null;
  }

  /// Replaces the input from code, which closes the popup.
  void replace(String text) {
    _lastText = text;
    _query = null;
    _input.text = text;
  }

  /// Puts the queued prompt [prompt] into the input, above the text that is there.
  void takeBack(String prompt) {
    final typed = text;
    replace(typed.trim().isEmpty ? prompt : '$prompt\n\n$typed');
    _shown = null;
  }

  /// Puts [text] into the input at the cursor, in place of a selection.
  void insert(String text) {
    final selection = _input.selection;
    final edited = _input.text.replaceRange(selection.start, selection.end, text);
    _input.text = edited;
    _input.selection = TextSelection.collapsed(offset: selection.start + text.length);
    _onEdit(edited);
  }

  /// Takes the selected text and drops the selection; null when nothing is selected.
  String? takeSelection() {
    final selection = _input.selection;
    if (selection.isCollapsed) return null;
    update(() => _input.selection = TextSelection.collapsed(offset: selection.end));
    return _input.text.substring(selection.start, selection.end);
  }

  /// Handles the keys that have no action: Up and Down browse [history], Tab completes. Null when [event] is
  /// none of them; false when the text field must get it.
  bool? onKey(KeyboardEvent event) {
    if (event.matches(LogicalKey.arrowUp, shift: false)) return _browse(-1);
    if (event.matches(LogicalKey.arrowDown, shift: false)) return _browse(1);
    if (!event.matches(LogicalKey.tab)) return null;
    // Only a `/command` name completes, not its arguments.
    if (_typedCommand case final typed?) {
      _tabDue = true;
      update(() => _openPopup(typed));
    }
    return true;
  }

  /// Up ([step] -1) on the top line of the input shows the previous prompt;
  /// Down (1) on the bottom line shows the next one, and after the newest the
  /// draft. On any other line the key moves the cursor: returns false.
  bool _browse(int step) {
    final (text, cursor) = (_input.text, _input.selection.extentOffset);
    final onEdge = step < 0 ? !text.substring(0, cursor).contains('\n') : !text.substring(cursor).contains('\n');
    final prompts = history.prompts;
    if (!onEdge || prompts.isEmpty) return false;
    final current = _shown ?? prompts.length;
    final next = (current + step).clamp(0, prompts.length);
    if (next == current) return true;
    if (_shown == null) _draft = text;
    _shown = next == prompts.length ? null : next;
    update(() => replace(_shown == null ? _draft : prompts[next]));
    return true;
  }

  // The popup.

  /// Takes the commands of a `commands` message.
  void takeCommands(Map<String, Object?> message) {
    _commands = commandsOf(message);
    if (_tabDue && _matches.isNotEmpty) _complete(_matches.first);
    _tabDue = false;
  }

  /// Called on each change of the input. An edit that leaves the cursor at the
  /// end of a `/command` name opens the popup, as in pi; any other closes it.
  void _onEdit(String text) {
    if (text == _lastText && !_cursorDue) return;
    _cursorDue = text != _lastText;
    _lastText = text;
    final typed = _typedCommand;
    if (_query == null && typed == null) return;
    update(() => typed == null ? _query = null : _openPopup(typed));
  }

  /// The text of the input before the cursor.
  String get _beforeCursor => _input.text.substring(0, _input.selection.extentOffset);

  /// The word before the cursor when it starts with `/`, else null.
  String? get _typedCommand => RegExp(r'(?:^|\s)(/\S*)$').firstMatch(_beforeCursor)?[1];

  /// Whether [_query] starts the input, where every command works. Later in
  /// the text only the inline ones do.
  bool get _queryLeads => _beforeCursor.trimLeft() == _query;

  void _openPopup(String typed) {
    if (_query == null) onCommandsNeeded();
    _query = typed;
    _marked = 0;
  }

  /// Puts [command] in place of the `/` word at the cursor; the other text stays.
  void _complete(Command command) {
    final (text, cursor) = (_input.text, _input.selection.extentOffset);
    final start = cursor - _query!.length;
    final rest = text.substring(cursor).replaceFirst(RegExp(r'^\S+'), '');
    final head = '${text.substring(0, start)}/${command.name} ';
    replace(head + (rest.startsWith(' ') ? rest.substring(1) : rest));
    _input.selection = TextSelection.collapsed(offset: head.length);
  }

  /// The commands that match [_query]: first the names that start with it,
  /// then those that contain it.
  List<Command> get _matches {
    final typed = _query?.substring(1).toLowerCase();
    if (typed == null) return const [];
    final usable = _queryLeads ? _commands : _commands.where((c) => c.inline);
    return [
      ...usable.where((c) => c.name.startsWith(typed)),
      ...usable.where((c) => !c.name.startsWith(typed) && c.name.contains(typed)),
    ];
  }

  /// Handles [event] while the popup shows; false when it is closed or does not
  /// use the key. Enter completes and runs a command that stands alone, as in
  /// pi; with other text around it, Enter only completes, and the next one sends.
  bool onPopupKey(KeyboardEvent event) {
    final matches = _matches;
    if (matches.isEmpty) return false;
    switch (event.logicalKey) {
      case LogicalKey.arrowUp:
        update(() => _marked = (_marked - 1) % matches.length);
      case LogicalKey.arrowDown:
        update(() => _marked = (_marked + 1) % matches.length);
      case LogicalKey.escape:
        update(() => _query = null);
      case LogicalKey.tab when !event.isShiftPressed:
        update(() => _complete(matches[_marked]));
      case LogicalKey.enter when !event.isShiftPressed:
        final command = '/${matches[_marked].name}';
        if (_input.text.trim() == _query) {
          _submit(command);
        } else if (command == _query) {
          return false;
        } else {
          update(() => _complete(matches[_marked]));
        }
      default:
        return false;
    }
    return true;
  }

  /// The rows of the popup, which shows under the input, as in pi: at most [Picker.rows]
  /// commands around the marked one, then `(marked/all)` when more match.
  List<Component> popup(Palette palette) {
    final matches = _matches;
    if (matches.isEmpty) return const [];
    final last = (matches.length - Picker.rows).clamp(0, matches.length);
    final first = (_marked - Picker.rows ~/ 2).clamp(0, last);
    final grey = TextStyle(color: palette.dim);
    final accent = TextStyle(color: palette.accent);
    // The descriptions start in one column. A name that is too long for it is cut.
    final longest = matches.fold(0, (longest, command) => max(longest, textWidth(command.name)));
    final nameWidth = (longest + 2).clamp(32, 40);
    String nameOf(Command command) {
      final name = cutText(command.name, nameWidth - 2);
      return name + ' ' * (nameWidth - textWidth(name));
    }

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
                      text: ' ${i == _marked ? '→' : ' '} ${nameOf(command)}',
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

  // The editor keys. Nocterm's text field has only some of them.

  /// Runs the editor action [id]: moves or deletes by word or to an end of the line.
  void edit(String id) {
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
      update(() => _input.selection = TextSelection.collapsed(offset: start == at ? end : start));
      return;
    }
    final edited = text.replaceRange(start, end, '');
    update(() {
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
}
