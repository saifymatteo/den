import 'dart:math' show max, min;

import 'package:nocterm/nocterm.dart';

import 'line.dart';
import 'theme.dart';

/// Whether [FormView] can show [form], a `form` message: one question with a single choice.
bool canShowForm(Map<Object?, Object?> form) =>
    form['questions'] is List && (form['questions'] as List).length == 1 && _questionOf(form)['multiple'] != true;

Map<Object?, Object?> _questionOf(Map<Object?, Object?> form) => (form['questions'] as List).first as Map;

/// A form of an extension in place of the input: Up and Down move the mark, Enter answers with the marked option,
/// Ctrl+N declines and Esc cancels. It gives [onAnswer] the fields of `form_answer` without the id.
class FormView extends StatefulComponent {
  const FormView({
    super.key,
    required this.form,
    required this.width,
    required this.maxRows,
    required this.marksFirst,
    required this.onAnswer,
    required this.onKey,
  });

  /// The `form` message.
  final Map<Object?, Object?> form;
  final int width;

  /// The rows that it can take. The marked option is always among them.
  final int maxRows;

  /// Whether the first option has the mark at the start. Without a mark, Enter does nothing.
  final bool marksFirst;
  final void Function(Map<String, Object?> answer) onAnswer;

  /// Gets the keys that the form does not use.
  final void Function(KeyboardEvent event) onKey;

  @override
  State<FormView> createState() => _FormViewState();
}

class _FormViewState extends State<FormView> {
  /// The index of the marked option; -1: none.
  late var _marked = component.marksFirst ? 0 : -1;

  Map<Object?, Object?> get _question => _questionOf(component.form);
  List<Map<Object?, Object?>> get _options => (_question['options'] as List).cast();

  void _mark(int at) => setState(() => _marked = at.clamp(0, _options.length - 1));

  bool _onKey(KeyboardEvent event) {
    if (event.matches(LogicalKey.keyN, ctrl: true)) {
      component.onAnswer({'action': 'decline'});
      return true;
    }
    switch (event.logicalKey) {
      case LogicalKey.escape:
        component.onAnswer({'action': 'cancel'});
      case LogicalKey.arrowUp when !event.isControlPressed:
        _mark(_marked - 1);
      case LogicalKey.arrowDown when !event.isControlPressed:
        _mark(_marked + 1);
      case LogicalKey.enter:
        if (_marked < 0) break;
        component.onAnswer({
          'action': 'submit',
          'answers': {
            '${_question['id']}': {
              'values': [_options[_marked]['value']],
            },
          },
        });
      default:
        component.onKey(event);
    }
    // No key may reach the terminal app: an unused Ctrl+C would end it.
    return true;
  }

  /// The label of [option], and under it whether it is recommended and what it means.
  List<List<LinePart>> _rowsOf(Map<Object?, Object?> option, Palette palette, {required bool marked}) {
    const mark = 'recommended';
    final width = component.width - 4;
    final dim = TextStyle(color: palette.dim);
    final recommended = option['recommended'] == true;
    final about = [if (recommended) mark, ?option['description']].join(' · ');
    return [
      for (final (i, line) in wrapText('${option['label']}', width).indexed)
        [(marked && i == 0 ? '› ' : '  ', null), (line, null)].map((part) {
          return (part.$1, marked ? TextStyle(color: palette.accent) : null);
        }).toList(),
      if (about.isNotEmpty)
        for (final (i, line) in wrapText(about, width).indexed)
          if (recommended && i == 0 && line.startsWith(mark))
            [('    $mark', TextStyle(color: palette.warning)), (line.substring(mark.length), dim)]
          else
            [('    $line', dim)],
    ];
  }

  @override
  Component build(BuildContext context) {
    final palette = Palette.of(context);
    final form = component.form;
    final name = ['${form['from']}', ?form['title']].join(': ');
    final rows = <List<LinePart>>[
      for (final line in wrapText('$name · enter answers · ctrl+n declines · esc cancels', component.width))
        [(line, TextStyle(color: palette.dim))],
      for (final line in wrapText('${_question['prompt']}', component.width))
        [(line, const TextStyle(fontWeight: FontWeight.bold))],
    ];
    var (start, end) = (0, 0);
    for (final (i, option) in _options.indexed) {
      if (i == _marked) start = rows.length;
      rows.addAll(_rowsOf(option, palette, marked: i == _marked));
      if (i == _marked) end = rows.length;
    }
    final first = min(start, max(0, end - component.maxRows));
    return Focusable(
      focused: true,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final row in rows.skip(first).take(component.maxRows)) partLine(component.width, row, const []),
        ],
      ),
    );
  }
}
