import 'dart:math' show max;

import 'package:characters/characters.dart';
import 'package:nocterm/nocterm.dart';
// Nocterm does not export how its text field wraps.
// ignore: implementation_imports
import 'package:nocterm/src/text/text_layout_engine.dart' show TextLayoutConfig, TextLayoutEngine;

import '../core/commands.dart';
import 'command_query.dart';
import 'file_query.dart';
import 'line.dart';
import 'menus.dart' show commandsOf;
import 'picker.dart' show Picker;
import 'prompt_draft.dart';
import 'prompt_history.dart';
import 'theme.dart' show Palette;

/// The input: its text and cursor, the prompts sent before, and the popup
/// that completes a `/command` with its arguments or the path of an `@file`.
///
/// Changes from a key go through [update]. [replace], [takeCommands], [takeChoices] and [takeFiles]
/// change the state at once: call them inside a `setState`.
class PromptEditor {
  PromptEditor({
    required this.history,
    required this.draft,
    required this.update,
    required this.onSubmit,
    required this.onCommandsNeeded,
    required this.onChoicesNeeded,
    required this.onFilesNeeded,
    this.home,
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

  /// Called when the popup opens for a command: the answer goes to [takeCommands].
  final void Function() onCommandsNeeded;

  /// Called when the popup needs the values that an argument can have: gives them, or null when the answer goes to
  /// [takeChoices] later.
  final List<Choice>? Function(String command, String? subcommand) onChoicesNeeded;

  /// Called when the popup needs the files under the working directory, or with a [directory] what is in that one:
  /// the answer goes to [takeFiles].
  final void Function(String? directory) onFilesNeeded;

  /// The home directory, which a `~` in an `@file` stands for.
  final String? home;

  final _input = TextEditingController();

  /// The `/command`, with its arguments, or the `@file` before the cursor that the popup matches; null while it is
  /// closed.
  String? _query;

  /// The commands of the last `commands` message.
  List<Command> _commands = const [];

  /// The command and the subcommand that [_choices] are for; null when [_query] has no place for a choice.
  (String, String?)? _choicesOf;

  /// Null until the answer comes.
  List<Choice>? _choices;

  /// The paths of the last `files` message, and those that match [_query]. The list can be long, so only a change
  /// of either matches again.
  List<String> _files = const [];

  /// The directory that [_files] is for; null: the working directory.
  String? _filesOf;
  List<PopupRow> _fileMatches = const [];

  /// The marked row of the popup; -1: none, so Enter runs the command as it stands.
  int _marked = 0;

  /// Tab was pressed before the answer came; the answer completes.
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

  /// The columns of the text field at the last build.
  int _width = 80;

  /// Where Up or Down last put the cursor, and the column it came from. The
  /// next one goes back to that column when a short line was between.
  ({int cursor, int column})? _vertical;

  void dispose() => _input.dispose();

  String get text => _input.text;

  /// The text field, [width] columns wide. [onKey] gets each key first; true when it took it.
  Component field(bool Function(KeyboardEvent event) onKey, {required int width}) {
    _width = width;
    return TextField(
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
  }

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

  /// Handles the keys that have no action: Up and Down move the cursor or browse [history], Tab completes. Null
  /// when [event] is none of them.
  bool? onKey(KeyboardEvent event) {
    if (event.matches(LogicalKey.arrowUp, shift: false)) return _upOrDown(-1);
    if (event.matches(LogicalKey.arrowDown, shift: false)) return _upOrDown(1);
    if (!event.matches(LogicalKey.tab)) return null;
    if (_typedWord case final typed?) {
      _tabDue = true;
      update(() => _openPopup(typed));
    }
    return true;
  }

  /// Up ([step] -1) and Down (1), as in pi. They move by a line on the screen,
  /// and from the top or bottom line to the start or end of the text. Up at the
  /// start shows the previous prompt. While an old prompt shows, both browse
  /// from the top and bottom line. Always true: the text field needs neither.
  bool _upOrDown(int step) {
    final cursor = _input.selection.extentOffset;
    final lines = _screenLines();
    // The text field draws a cursor between two parts of a wrapped line at the end of the first.
    final line = lines.indexWhere((l) => cursor <= l.start + l.text.length);
    final onEdge = line == (step < 0 ? 0 : lines.length - 1);
    if (onEdge && (_shown != null || step < 0 && cursor == 0)) {
      _browse(step);
      return true;
    }
    if (onEdge) {
      _moveTo(step < 0 ? 0 : _input.text.length);
      return true;
    }
    final column = _vertical?.cursor == cursor
        ? _vertical!.column
        : textWidth(lines[line].text.substring(0, max(0, cursor - lines[line].start)));
    final target = lines[line + step];
    final at = target.start + _offsetAt(target.text, column, atLeastOne: target.wrapped);
    _moveTo(at);
    _vertical = (cursor: at, column: column);
    return true;
  }

  /// The lines of the input on the screen, with where each starts in the text.
  /// [wrapped] is true when a line goes on with the one before.
  List<({int start, String text, bool wrapped})> _screenLines() {
    // The text field keeps one column for the cursor.
    final config = TextLayoutConfig(maxWidth: max<int>(1, _width - 1));
    final lines = <({int start, String text, bool wrapped})>[];
    var start = 0;
    for (final paragraph in _input.text.split('\n')) {
      var at = 0;
      for (final (i, text) in TextLayoutEngine.layout(paragraph, config).lines.indexed) {
        // The layout can drop a zero-width space at the start of a row.
        at = paragraph.indexOf(text, at);
        lines.add((start: start + at, text: text, wrapped: i > 0));
        at += text.length;
      }
      start += paragraph.length + 1;
    }
    return lines;
  }

  /// The offset in [line] of the sign at [column]. With [atLeastOne] it is after
  /// the first sign: the start of a wrapped line shows as the end of the line before.
  static int _offsetAt(String line, int column, {required bool atLeastOne}) {
    var (offset, width) = (0, 0);
    for (final sign in line.characters) {
      width += textWidth(sign);
      if (width > column && !(atLeastOne && offset == 0)) break;
      offset += sign.length;
    }
    return offset;
  }

  void _moveTo(int cursor) => update(() => _input.selection = TextSelection.collapsed(offset: cursor));

  /// Shows the previous prompt ([step] -1) with the cursor at its start, or the
  /// next one (1) with the cursor at its end, and after the newest the draft.
  void _browse(int step) {
    final prompts = history.prompts;
    final current = _shown ?? prompts.length;
    final next = (current + step).clamp(0, prompts.length);
    if (next == current) return;
    if (_shown == null) _draft = text;
    _shown = next == prompts.length ? null : next;
    update(() {
      replace(_shown == null ? _draft : prompts[next]);
      _input.selection = TextSelection.collapsed(offset: step < 0 ? 0 : text.length);
    });
  }

  // The popup.

  /// Takes the commands of a `commands` message.
  void takeCommands(Map<String, Object?> message) {
    _commands = commandsOf(message);
    if (_query == null || _forFile) return;
    _askChoices();
    if (_command != null) _marked = _firstMark;
    _completeDue();
  }

  /// Takes the values of a `choices` message.
  void takeChoices(Map<String, Object?> message) {
    // A late answer, for an argument that the user left.
    if ((message['command'], message['subcommand']) != _choicesOf || _query == null) return;
    _choices = [for (final choice in (message['choices'] as List).cast<Map>()) Choice.fromJson(choice)];
    _marked = _firstMark;
    _completeDue();
  }

  /// Takes the paths of a `files` message.
  void takeFiles(Map<String, Object?> message) {
    // A late answer, for a directory that the user left.
    if (message['directory'] != _filesOf) return;
    _files = (message['files'] as List).cast<String>();
    if (!_forFile) return;
    // The list can be shorter than the one before.
    _marked = 0;
    _matchFiles(FileQuery(_query!, home: home));
    _completeDue();
  }

  /// Completes for a Tab that waited for the answer.
  void _completeDue() {
    if (_choicesOf != null && _choices == null) return;
    if (_tabDue && _matches.isNotEmpty) _complete(_matches.first, enter: true);
    _tabDue = false;
  }

  /// Called on each change of the input. An edit that leaves the cursor at the
  /// end of a `/command` or an `@file` opens the popup, as in pi; any other closes it.
  void _onEdit(String text) {
    if (text == _lastText && !_cursorDue) return;
    _cursorDue = text != _lastText;
    // An edited old prompt is a draft of its own.
    if (_cursorDue) {
      _shown = null;
      _tabDue = false;
    }
    _lastText = text;
    final typed = _typedWord;
    if (_query == null && typed == null) return;
    update(() => typed == null ? _query = null : _openPopup(typed));
  }

  /// The text of the input before the cursor.
  String get _beforeCursor => _input.text.substring(0, _input.selection.extentOffset);

  /// The word before the cursor when it starts with `/` or `@`, else the command that starts the input, else null.
  String? get _typedWord {
    final text = _beforeCursor;
    return FileQuery.wordIn(text) ??
        RegExp(r'(?:^|\s)(/\S*)$').firstMatch(text)?[1] ??
        RegExp(r'^\s*(/\S[\s\S]*)$').firstMatch(text)?[1];
  }

  /// Whether the popup is open for a file.
  bool get _forFile => _query?.startsWith('@') ?? false;

  /// Whether [_query] starts the input, where every command works. Later in
  /// the text only the inline ones do.
  bool get _queryLeads => _beforeCursor.trimLeft() == _query;

  /// The command of [_query] when the user types what follows its name, else null.
  CommandQuery? get _command => _query == null || _forFile ? null : CommandQuery.read(_query!, _commands);

  /// The row that is marked first. None after a space when the command can run as it stands: Enter then must not take
  /// a value that the user did not choose.
  int get _firstMark => _command?.isComplete == true ? -1 : 0;

  void _openPopup(String typed) {
    final opens = _query?[0] != typed[0];
    _query = typed;
    if (!_forFile) {
      if (opens) {
        // Those of an earlier popup can be old, or of another command.
        _choicesOf = null;
        _choices = null;
        onCommandsNeeded();
      }
      _askChoices();
      _marked = _firstMark;
      return;
    }
    _marked = 0;
    final query = FileQuery(typed, home: home);
    final moved = query.directory != _filesOf;
    if (moved) {
      _filesOf = query.directory;
      _files = const [];
    }
    _matchFiles(query);
    if (opens || moved) onFilesNeeded(query.directory);
  }

  /// Asks for the choices of the argument at the cursor, once while the user types it.
  void _askChoices() {
    final needed = _command?.choicesOf;
    if (needed == _choicesOf) return;
    _choicesOf = needed;
    _choices = needed == null ? null : onChoicesNeeded(needed.$1, needed.$2);
  }

  void _matchFiles(FileQuery query) => _fileMatches = [
    for (final (:name, :parent, :text) in query.choices(_files))
      (label: name, detail: parent, text: text, needsMore: false, isValue: false),
  ];

  /// Puts [choice] in place of the word at the cursor; the other text stays. With [enter], the popup stays open after
  /// a directory or a command and shows what can follow.
  void _complete(PopupRow choice, {bool enter = false}) {
    final ofFile = _forFile;
    final (text, cursor) = (_input.text, _input.selection.extentOffset);
    final before = text.substring(0, cursor - _query!.length);
    // What is left of the typed word goes. That of a file ends before a closing bracket or quote, except its own quote.
    final word = choice.isValue
        ? r'^[\s\S]+'
        : !_forFile
        ? r'^\S+'
        : _query!.startsWith('@"')
        ? '^"'
        : r'''^[^\s"'`)\]}>]+''';
    final rest = text.substring(cursor).replaceFirst(RegExp(word), '');
    if (enter && _forFile && choice.label.endsWith('/')) {
      // The cursor stays before the closing quote.
      final quote = choice.text.endsWith('"') ? '"' : '';
      final typed = choice.text.substring(0, choice.text.length - quote.length);
      replace('$before$typed$quote$rest');
      _input.selection = TextSelection.collapsed(offset: before.length + typed.length);
      // It is still the popup of a file: only another directory needs a new list.
      _query = '@';
      _openPopup(typed);
      return;
    }
    final head = '$before${choice.text} ';
    replace(head + (rest.startsWith(' ') ? rest.substring(1) : rest));
    _input.selection = TextSelection.collapsed(offset: head.length);
    if (!enter || ofFile || before.trim().isNotEmpty) return;
    // It is still the popup of a command: the list of them is not new.
    _query = '/';
    _openPopup(_typedWord!);
  }

  /// What matches [_query].
  List<PopupRow> get _matches {
    if (_query == null) return const [];
    if (_forFile) return _fileMatches;
    if (_command case final command?) return command.rows(_choices ?? const []);
    final usable = _queryLeads ? _commands : _commands.where((c) => c.inline);
    return [
      for (final c in matching(usable, _query!.substring(1), (c) => c.name))
        (
          label: c.name,
          detail: c.description,
          text: '/${c.name}',
          needsMore: c.argument?.required == true,
          isValue: false,
        ),
    ];
  }

  /// Handles [event] while the popup shows; false when it is closed or does not
  /// use the key. Enter completes and runs a command that stands alone, as in
  /// pi, unless it still needs an argument; for a file or with other text around it, Enter only completes, and the
  /// next one sends.
  bool onPopupKey(KeyboardEvent event) {
    final matches = _matches;
    if (matches.isEmpty) return false;
    switch (event.logicalKey) {
      case LogicalKey.arrowUp:
        update(() => _marked = (_marked < 0 ? -1 : _marked - 1) % matches.length);
      case LogicalKey.arrowDown:
        update(() => _marked = (_marked + 1) % matches.length);
      case LogicalKey.escape:
        update(() => _query = null);
      case LogicalKey.tab when !event.isShiftPressed:
        update(() => _complete(matches[max(0, _marked)], enter: true));
      case LogicalKey.enter when !event.isShiftPressed:
        if (_marked < 0) return false;
        final choice = matches[_marked].text;
        if (!_forFile && _input.text.trim() == _query!.trim()) {
          matches[_marked].needsMore ? update(() => _complete(matches[_marked], enter: true)) : _submit(choice);
        } else if (choice == _query) {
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
  /// choices around the marked one, then `(marked/all)` when more match, then the free text that the user can type.
  List<Component> popup(Palette palette) {
    final matches = _matches;
    final freeText = _command?.freeText;
    if (matches.isEmpty && freeText == null) return const [];
    final last = (matches.length - Picker.rows).clamp(0, matches.length);
    final first = (_marked - Picker.rows ~/ 2).clamp(0, last);
    final grey = TextStyle(color: palette.dim);
    final accent = TextStyle(color: palette.accent);
    // The details start in one column. A label that is too long for it is cut.
    final labels = [for (final choice in matches) choice.label, ?freeText?.usage];
    final longest = labels.fold(0, (longest, label) => max(longest, label.length));
    final labelWidth = (longest + 2).clamp(32, 40);
    String padded(String label) {
      final cut = cutText(label, labelWidth - 2);
      return cut + ' ' * (labelWidth - textWidth(cut));
    }

    return [
      for (final (i, choice) in matches.indexed.skip(first).take(Picker.rows))
        Row(
          children: [
            Expanded(
              child: RichText(
                maxLines: 1,
                text: TextSpan(
                  children: [
                    TextSpan(
                      text: ' ${i == _marked ? '→' : ' '} ${padded(choice.label)}',
                      style: i == _marked ? accent : null,
                    ),
                    TextSpan(text: choice.detail ?? '', style: i == _marked ? accent : grey),
                  ],
                ),
              ),
            ),
          ],
        ),
      if (matches.length > Picker.rows)
        Row(
          children: [
            Expanded(child: Text('   (${_marked < 0 ? '' : '${_marked + 1}/'}${matches.length})', style: grey)),
          ],
        ),
      if (freeText != null)
        Row(
          children: [
            Expanded(child: Text('   ${padded(freeText.usage)}${freeText.description}', style: grey, maxLines: 1)),
          ],
        ),
    ];
  }

  // The editor keys. Nocterm's text field has only some of them.

  /// Runs the editor action [id]: moves or deletes by word or to an end of the line.
  void edit(String id) {
    _vertical = null;
    final (text, at) = (_input.text, _input.selection.extentOffset);
    final lineStart = at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1;
    final lineEnd = text.indexOf('\n', at) < 0 ? text.length : text.indexOf('\n', at);
    final (start, end) = switch (id) {
      'tui.editor.cursorWordLeft' || 'tui.editor.deleteWordBackward' => (_wordStart(text, at), at),
      'tui.editor.cursorWordRight' || 'tui.editor.deleteWordForward' => (at, _wordEnd(text, at)),
      'tui.editor.cursorLineStart' || 'tui.editor.deleteToLineStart' => (lineStart, at),
      _ => (at, lineEnd),
    };
    if (start == end) return;
    if (id.startsWith('tui.editor.cursor')) {
      _moveTo(start == at ? end : start);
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
  /// characters or of other signs, as in pi. At the start of a line it is the
  /// end of the line before.
  static int _wordStart(String text, int at) {
    if (at > 0 && text[at - 1] == '\n') return at - 1;
    var i = at;
    while (i > 0 && text[i - 1] != '\n' && _isSpace(text[i - 1])) {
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
    if (at < text.length && text[at] == '\n') return at + 1;
    var i = at;
    while (i < text.length && text[i] != '\n' && _isSpace(text[i])) {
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
