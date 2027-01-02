import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';

import 'form_answer.dart';
import 'keymap.dart';
import 'line.dart';
import 'prompt_draft.dart';
import 'prompt_editor.dart';
import 'prompt_history.dart';
import 'theme.dart';

/// The extension that asks, and the title of its [form].
String formTitle(Map<Object?, Object?> form) => ['${form['from']}', ?form['title']].join(': ');

/// The rows of one thing that can have the mark, or of the question over the options.
typedef _Block = List<List<LinePart>>;

/// The text field: what it is for, the index of the block that it belongs to, and what takes its text. Enter also runs
/// [onEnter].
typedef _Field = ({String title, int block, void Function(String text) save, void Function()? onEnter});

/// A form of an extension in place of the input: a page for each question, then one to review the answers. It gives
/// [onAnswer] the fields of `form_answer` without the id. Its top lines name the keys. Enter in a form with one question
/// sends the answer without the review. What loses answers asks for a second press.
class FormView extends StatefulComponent {
  const FormView({
    super.key,
    required this.form,
    required this.answers,
    required this.asideKey,
    required this.width,
    required this.maxRows,
    required this.marksFirst,
    required this.keymap,
    required this.onAnswer,
    required this.onKey,
    required this.onQuit,
  });

  /// The `form` message.
  final Map<Object?, Object?> form;

  /// One for each question. They outlive this view, so the user can set a form aside and go on later.
  final List<FormAnswer> answers;

  /// The key that sets the form aside; null for one that a turn waits for.
  final String? asideKey;
  final int width;

  /// The rows that it can take. The marked row is always among them, and a long text in the text field can take more.
  final int maxRows;

  /// Whether the first option has the mark at the start. Without a mark, only the keys that move it work, so the text
  /// that the user types when the form opens answers nothing.
  final bool marksFirst;

  /// For the keys of the text field.
  final Keymap keymap;
  final void Function(Map<String, Object?> answer) onAnswer;

  /// Gets the keys that the form does not use. inField: the text field is open, so [FormViewState.insert] works.
  final void Function(KeyboardEvent event, {required bool inField}) onKey;

  /// Called on the second Ctrl+C in a row.
  final void Function() onQuit;

  @override
  State<FormView> createState() => FormViewState();
}

class FormViewState extends State<FormView> {
  List<FormAnswer> get _answers => component.answers;

  /// The index of the question that shows; after the last one comes the review.
  int _page = 0;

  /// The index of the marked row: an option, and after them the own answer. In the review a question, and after them
  /// the two actions. -1: none.
  late int _marked = component.marksFirst ? 0 : -1;

  /// The first row of the page that shows, and how many rows the user went up from where the mark puts it.
  int _first = 0;
  int _scroll = 0;

  _Field? _field;
  late final _editor = PromptEditor(
    history: PromptHistory.memory(),
    draft: PromptDraft.memory(),
    update: setState,
    onSubmit: (_) {},
    onCommandsNeeded: () {},
    onChoicesNeeded: (_, _) => const [],
    onFilesNeeded: (_) {},
  );

  /// The action that waits for a second press of its key: `cancel` or `decline`.
  String? _asked;

  /// The last key was Ctrl+C.
  bool _ctrlC = false;

  @override
  void dispose() {
    _field?.save(_editor.text);
    _editor.dispose();
    super.dispose();
  }

  /// Puts [text] into the open text field, at the cursor. It stands for the image at the path [image], if given. False
  /// when no field is open.
  bool insert(String text, {String? image}) {
    if (_field == null) return false;
    if (image != null) _answer.images[text.trim()] = image;
    setState(() => _editor.insert(text));
    return true;
  }

  bool get _several => _answers.length > 1;
  bool get _inReview => _page == _answers.length;
  FormAnswer get _answer => _answers[_page];
  bool get _ownMarked => !_inReview && _marked == _answer.options.length;

  /// The marked option, or null.
  Map<Object?, Object?>? get _option => _inReview || _marked < 0 || _ownMarked ? null : _answer.options[_marked];

  int get _send => _answers.length;
  int get _explain => _answers.length + 1;

  // What the keys do. Each runs in a `setState`.

  void _mark(int at) {
    _marked = at.clamp(0, _inReview ? _explain : _answer.options.length);
    _scroll = 0;
  }

  void _goTo(int page) {
    _page = page % (_answers.length + 1);
    if (_inReview) return _mark(_send);
    final answer = _answer;
    final chosen = answer.options.indexWhere((option) => answer.isChosen('${option['value']}'));
    _mark(chosen < 0 && answer.ownChosen ? answer.options.length : chosen);
  }

  /// To the next page. The answer of a form with one question needs no review.
  void _goOn() => !_several && _answer.answered ? _submit() : _goTo(_page + 1);

  void _submit({bool clarify = false}) => component.onAnswer({
    'action': 'submit',
    'answers': {
      for (final answer in _answers)
        if (answer.toJson() case final fields when fields.isNotEmpty) '${answer.question['id']}': fields,
    },
    if (clarify) 'clarify': true,
  });

  void _enter() {
    if (_inReview) {
      if (_marked < _send) return _goTo(_marked);
      return _submit(clarify: _marked == _explain);
    }
    final answer = _answer;
    if (_ownMarked && !answer.ownChosen) return _writeOwn();
    if (_option case final option? when !answer.multiple) answer.choose('${option['value']}');
    _goOn();
  }

  void _space() {
    if (_ownMarked) return _writeOwn();
    if (_option case final option?) _answer.toggle('${option['value']}');
  }

  /// A number chooses an option, and it never sends the form.
  void _number(int number) {
    if (_inReview) return number <= 2 ? _mark(_send + number - 1) : null;
    final answer = _answer;
    if (number > answer.options.length + 1) return;
    _mark(number - 1);
    final option = _option;
    if (option == null) return _writeOwn();
    if (answer.multiple) return answer.toggle('${option['value']}');
    answer.choose('${option['value']}');
    if (_several) _goOn();
  }

  void _write(_Field field, String text) {
    _field = field;
    _editor.replace(text);
  }

  void _writeOwn() {
    final answer = _answer;
    _write((
      title: 'Your own answer',
      block: _marked + 1,
      save: (text) => answer.own = text,
      onEnter: () {
        answer.chooseOwn();
        if (answer.ownChosen && !answer.multiple) _goOn();
      },
    ), answer.own);
  }

  void _writeNote() {
    final answer = _answer;
    _write((title: 'Note to the question', block: 0, save: (text) => answer.note = text, onEnter: null), answer.note);
  }

  void _writeOptionNote(Map<Object?, Object?> option) {
    final (notes, value) = (_answer.optionNotes, '${option['value']}');
    _write((
      title: 'Note to "${option['label']}"',
      block: _marked + 1,
      save: (text) => notes[value] = text,
      onEnter: null,
    ), notes[value] ?? '');
  }

  void _closeField({required bool enter}) {
    final field = _field!;
    _field = null;
    field.save(_editor.text);
    if (enter) field.onEnter?.call();
  }

  /// No key may reach the terminal app, so the page takes all of them: an unused Ctrl+C would end it.
  bool _onKey(KeyboardEvent event) {
    final ctrlCBefore = _ctrlC;
    _ctrlC = event.matches(LogicalKey.keyC, ctrl: true);
    if (_ctrlC) {
      ctrlCBefore ? component.onQuit() : setState(_field == null ? () => _asked = null : _editor.clear);
      return true;
    }
    if (_field != null) return _onFieldKey(event);
    final ends = event.logicalKey == LogicalKey.escape
        ? 'cancel'
        : event.matches(LogicalKey.keyN, ctrl: true)
        ? 'decline'
        : null;
    if (_asked case final asked?) {
      setState(() => _asked = null);
      if (ends == asked) component.onAnswer({'action': ends});
    } else if (ends != null) {
      _answers.any((answer) => answer.touched) ? setState(() => _asked = ends) : component.onAnswer({'action': ends});
    } else if (_keyAction(event) case final action?) {
      setState(action);
    } else {
      component.onKey(event, inField: false);
    }
    return true;
  }

  /// What [event] does on a page; null when the form does not use it.
  void Function()? _keyAction(KeyboardEvent event) {
    if (event.isControlPressed || event.isAltPressed || event.isMetaPressed) return null;
    switch (event.logicalKey) {
      case LogicalKey.arrowUp:
        // A question that is longer than the screen.
        return _marked == 0 ? () => _scroll += _first > 0 ? 1 : 0 : () => _mark(_marked - 1);
      case LogicalKey.arrowDown:
        return _scroll > 0 ? () => _scroll-- : () => _mark(_marked + 1);
      case LogicalKey.tab:
        return () => _goTo(_page + (event.isShiftPressed ? -1 : 1));
      case LogicalKey.arrowLeft:
        return () => _goTo(_page - 1);
      case LogicalKey.arrowRight:
        return () => _goTo(_page + 1);
    }
    if (_marked < 0) return null;
    switch (event.logicalKey) {
      // The mark can be out of sight.
      case LogicalKey.enter || LogicalKey.space when _scroll > 0:
        return () => _scroll = 0;
      case LogicalKey.enter:
        return _enter;
      case LogicalKey.space:
        return _space;
      case LogicalKey.keyN when !_inReview:
        if (event.isShiftPressed || event.character == 'N') return _writeNote;
        final option = _option;
        return option == null ? () {} : () => _writeOptionNote(option);
    }
    final digit = event.logicalKey.keyId - LogicalKey.digit0.keyId;
    return digit >= 1 && digit <= 9 ? () => _number(digit) : null;
  }

  bool _onFieldKey(KeyboardEvent event) {
    final addsLine = event.isShiftPressed || event.isControlPressed || event.isAltPressed;
    switch (event.logicalKey) {
      case LogicalKey.escape:
        setState(() => _closeField(enter: false));
      case LogicalKey.enter when !addsLine:
        setState(() => _closeField(enter: true));
      case LogicalKey.tab:
        break;
      default:
        final action = component.keymap.actionOf(event);
        if (action == null) return _editor.onKey(event) ?? component.keymap.isIdle(event);
        action.startsWith('tui.editor.') ? _editor.edit(action) : component.onKey(event, inField: true);
    }
    return true;
  }

  // What shows.

  /// The title and what each key does now, the keys that matter most first.
  List<String> get _keys {
    final title = formTitle(component.form);
    final ends = [if (component.asideKey case final key?) '$key sets it aside', 'esc cancels', 'ctrl+n declines'];
    if (_field case final field?) {
      return [
        title,
        ...field.onEnter == null ? ['enter or esc saves'] : ['enter answers', 'esc goes back'],
        'shift+enter adds a line',
      ];
    }
    final pages = _several ? 'tab ←→ questions' : 'tab reviews';
    if (_inReview) {
      final enter = _marked < _send
          ? 'enter changes it'
          : _marked == _send
          ? 'enter sends'
          : 'enter asks';
      return [title, enter, '↑↓ move', _several ? pages : 'tab back', ...ends];
    }
    if (_marked < 0) return [title, '↑↓ mark an option', pages, ...ends];
    final answer = _answer;
    final next = !_several && answer.answered ? 'enter sends' : 'enter goes on';
    final numbers = min(9, answer.options.length + 1);
    return [
      title,
      if (_ownMarked) ...[
        answer.ownChosen ? next : 'enter writes',
        if (answer.ownChosen) 'space changes the text',
      ] else if (answer.multiple) ...[
        next,
        'space turns on or off',
      ] else ...[
        _several ? 'enter chooses and goes on' : 'enter sends',
        'space chooses',
      ],
      '1-$numbers choose',
      pages,
      ...ends,
      if (!_ownMarked) 'n adds a note',
      'N one to the question',
    ];
  }

  /// The pages in one line; on a screen that is too narrow only the one that shows.
  List<LinePart> _tabs(Palette palette) {
    LinePart tab(int page) {
      final sign = page == _answers.length
          ? ''
          : _answers[page].answered
          ? '✓ '
          : '○ ';
      final name = page == _answers.length ? 'Review' : '${_answers[page].question['label'] ?? 'Q${page + 1}'}';
      final shows = page == _page;
      return (
        '${shows ? '› ' : '  '}$sign$name ',
        shows ? TextStyle(color: palette.accent, fontWeight: FontWeight.bold) : TextStyle(color: palette.dim),
      );
    }

    final all = [for (var page = 0; page <= _answers.length; page++) tab(page)];
    if (widthOf(all) <= component.width) return all;
    final place = _inReview ? '' : '${_page + 1} of ${_answers.length} ';
    return [(place, TextStyle(color: palette.dim)), tab(_page)];
  }

  /// [text] behind [start], which stands before its first line only.
  _Block _wrapped(String start, String text, TextStyle? style) => [
    for (final (i, line) in wrapText(text, component.width - textWidth(start)).indexed)
      [(i == 0 ? start : ' ' * textWidth(start), style), (line, style)],
  ];

  /// A row that can have the mark, with [about] under it.
  _Block _row(int index, String start, String text, Palette palette, [_Block about = const []]) {
    final marked = index == _marked;
    final style = marked ? TextStyle(color: palette.accent) : null;
    return [..._wrapped('${marked ? '› ' : '  '}$start', text, style), ...about];
  }

  _Block _noteRows(String indent, String name, String? note, TextStyle style) =>
      note == null || note.trim().isEmpty ? const [] : _wrapped('$indent$name: ', note.trim(), style);

  List<_Block> _questionBlocks(Palette palette) {
    final answer = _answer;
    final dim = TextStyle(color: palette.dim);
    final indent = ' ' * 8;
    String start(int index, {required bool chosen}) {
      final number = index < 9 ? '${index + 1}' : ' ';
      final (on, off) = answer.multiple ? ('[x]', '[ ]') : ('(•)', '( )');
      return '$number ${chosen ? on : off} ';
    }

    return [
      [
        ..._wrapped('', '${answer.question['prompt']}', const TextStyle(fontWeight: FontWeight.bold)),
        ..._noteRows('', 'note', answer.note, dim),
      ],
      for (final (i, option) in answer.options.indexed)
        _row(i, start(i, chosen: answer.isChosen('${option['value']}')), '${option['label']}', palette, [
          ..._about(option, indent, palette),
          ..._noteRows(indent, 'note', answer.optionNotes['${option['value']}'], dim),
        ]),
      _row(
        answer.options.length,
        start(answer.options.length, chosen: answer.ownChosen),
        'Your own answer',
        palette,
        answer.own.trim().isEmpty ? const [] : _wrapped(indent, answer.own.trim(), answer.ownChosen ? null : dim),
      ),
    ];
  }

  /// Whether [option] is recommended and what it means.
  _Block _about(Map<Object?, Object?> option, String indent, Palette palette) {
    const mark = 'recommended';
    final recommended = option['recommended'] == true;
    final about = [if (recommended) mark, ?option['description']].join(' · ');
    if (about.isEmpty) return const [];
    final dim = TextStyle(color: palette.dim);
    return [
      for (final (i, row) in _wrapped(indent, about, dim).indexed)
        if (recommended && i == 0 && row.last.$1.startsWith(mark))
          [row.first, (mark, TextStyle(color: palette.warning)), (row.last.$1.substring(mark.length), dim)]
        else
          row,
    ];
  }

  List<_Block> _reviewBlocks(Palette palette) {
    final dim = TextStyle(color: palette.dim);
    final warning = TextStyle(color: palette.warning);
    final open = _answers.where((answer) => !answer.answered).length;
    return [
      [
        [('Review your answers', const TextStyle(fontWeight: FontWeight.bold))],
      ],
      for (final (i, answer) in _answers.indexed)
        _row(i, answer.answered ? '✓ ' : '○ ', '${_name(answer)}: ${_given(answer)}', palette, [
          ..._noteRows(' ' * 4, 'note', answer.note, dim),
          for (final option in answer.options)
            ..._noteRows(' ' * 4, 'note to ${option['label']}', answer.optionNotes['${option['value']}'], dim),
        ]),
      _row(_send, '1 ', 'Send', palette, [
        if (open > 0)
          ..._wrapped(' ' * 4, open == 1 ? '1 question has no answer' : '$open questions have no answer', warning),
      ]),
      _row(_explain, '2 ', 'Ask for an explanation first', palette, [
        ..._wrapped(' ' * 4, 'of what your notes ask, or of the open questions', dim),
      ]),
    ];
  }

  static String _name(FormAnswer answer) =>
      '${answer.question['label'] ?? '${answer.question['prompt']}'.split('\n').first}';

  static String _given(FormAnswer answer) => answer.answered
      ? [
          for (final option in answer.options)
            if (answer.isChosen('${option['value']}')) option['label'],
          if (answer.ownChosen) '"${answer.own.trim()}"',
        ].join(', ')
      : 'no answer';

  /// The rows of [blocks] that fit into [room], with those of the block [at] among them, and signs where more follow.
  _Block _window(List<_Block> blocks, int at, int room, TextStyle dim) {
    final rows = blocks.expand((block) => block).toList();
    _first = 0;
    if (rows.length <= room) return rows;
    final start = blocks.take(at).fold(0, (sum, block) => sum + block.length);
    final end = start + blocks[at].length;
    // Two rows for the signs; without room for them, all rows are for the page.
    final signs = room >= 4;
    final inner = signs ? room - 2 : room;
    final first = (min(start, max(0, end - inner)) - _scroll).clamp(0, rows.length - inner);
    if (!signs) return rows.sublist(_first = first, first + inner);
    // A sign in place of a single row would hide as much as it tells.
    final above = first > 1;
    final below = first + inner < rows.length - 1;
    _first = above ? first : 0;
    return [
      if (above) [('  ↑ more', dim)],
      ...rows.sublist(_first, below ? first + inner : rows.length),
      if (below) [('  ↓ more', dim)],
    ];
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final dim = TextStyle(color: palette.dim);
    final width = component.width;
    final asked = switch (_asked) {
      'cancel' => 'esc again drops your answers and cancels',
      'decline' => 'ctrl+n again drops your answers and declines',
      _ => null,
    };
    final keys = asked == null ? _keys : [asked, 'any other key goes back'];
    final top = <List<LinePart>>[
      for (final line in _joined(keys, width).take(max(1, component.maxRows ~/ 3)))
        [(line, asked == null ? dim : TextStyle(color: palette.warning))],
      if (_several) _tabs(palette),
    ];
    final field = _field;
    final fieldWidth = width - 2;
    final fieldRows = field == null ? 0 : 1 + wrapText(_editor.text, fieldWidth - 1).length;
    final room = max(0, component.maxRows - top.length - fieldRows);
    final page = _window(
      _inReview ? _reviewBlocks(palette) : _questionBlocks(palette),
      field?.block ?? _marked + 1,
      room,
      dim,
    );
    return Focusable(
      focused: field == null,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in [...top, ...page]) partLine(width, row, const []),
          if (field != null) ...[
            partLine(width, [(field.title, TextStyle(color: palette.accent))], const []),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('› ', style: TextStyle(color: palette.accent)),
                Expanded(child: _editor.field(_onKey, width: fieldWidth)),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// [parts] in lines of [width] columns. A line ends between two parts.
  static List<String> _joined(List<String> parts, int width) {
    final lines = <String>[];
    for (final part in parts) {
      final text = cutText(part, width);
      if (lines.isNotEmpty && textWidth('${lines.last} · $text') <= width) {
        lines.last += ' · $text';
      } else {
        lines.add(text);
      }
    }
    return lines;
  }
}
