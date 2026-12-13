import 'dart:async';
import 'dart:convert';

import 'package:nocterm/nocterm.dart';

/// Thinking levels in Shift+Tab order (as `thinkingLevels` in the core).
const _levels = ['off', 'minimal', 'low', 'medium', 'high', 'xhigh'];

/// Lines of a tool result shown before it is cut.
const shortResultLines = 4;

/// The terminal client. It knows the core only through the client protocol:
/// it reads [messages], writes with [send], and starts from [info] (the
/// `session` message).
///
/// Keys: Enter sends, Esc (or Ctrl+C during a turn) cancels, Ctrl+O expands
/// or cuts the tool results, Shift+Tab sets the next thinking level,
/// PageUp/PageDown scroll, Ctrl+C when idle quits.
class DenTui extends StatefulComponent {
  const DenTui({super.key, required this.messages, required this.send, required this.info, this.onQuit});

  final Stream<Map<String, Object?>> messages;
  final void Function(Map<String, Object?> message) send;
  final Map<String, Object?> info;

  /// Called on Ctrl+C when no turn runs. Default: [shutdownApp].
  final void Function()? onQuit;

  @override
  State<DenTui> createState() => _DenTuiState();
}

sealed class _Block {}

class _Note extends _Block {
  _Note(this.text, this.color);
  final String text;
  final Color color;
}

class _Reply extends _Block {
  final text = StringBuffer();
}

class _Thinking extends _Block {
  final text = StringBuffer();
}

class _Tool extends _Block {
  _Tool(this.name, this.input);
  final String name;
  final Object? input;

  /// Partial output while the tool runs; the result replaces it.
  final output = StringBuffer();
  String? result;
  bool isError = false;
}

class _DenTuiState extends State<DenTui> {
  final _blocks = <_Block>[];
  final _tools = <Object?, _Tool>{};
  final _input = TextEditingController();
  final _scroll = AutoScrollController();
  late final StreamSubscription<Map<String, Object?>> _sub;
  final _status = <String, String>{};
  Map<String, Object?>? _meter;
  bool _busy = false;
  bool _expanded = false;

  /// The current model, from [DenTui.info] and each `model` message.
  late Map<String, Object?> _model = {
    for (final key in ['provider', 'model', 'level']) key: component.info[key],
  };

  @override
  void initState() {
    super.initState();
    final info = component.info;
    _status.addAll(((info['status'] as Map?) ?? {}).cast<String, String>());
    _meter = (info['meter'] as Map?)?.cast<String, Object?>();
    _blocks.add(_Note('den · ${info['provider']} · session ${info['id']}', Colors.grey));
    for (final warning in (info['warnings'] as List?) ?? const []) {
      _blocks.add(_Note('warning: $warning', Colors.yellow));
    }
    _sub = component.messages.listen((m) => setState(() => _receive(m)));
  }

  @override
  void dispose() {
    _sub.cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _receive(Map<String, Object?> m) {
    switch (m['type']) {
      case 'text_delta':
        if (_blocks.lastOrNull is! _Reply) _blocks.add(_Reply());
        (_blocks.last as _Reply).text.write(m['text']);
      case 'thinking_delta':
        if (_blocks.lastOrNull is! _Thinking) _blocks.add(_Thinking());
        (_blocks.last as _Thinking).text.write(m['text']);
      case 'tool_call':
        final tool = _Tool('${m['name']}', m['input']);
        _tools[m['id']] = tool;
        _blocks.add(tool);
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
      case 'status':
        final (id, text) = ('${m['id']}', m['text'] as String?);
        text == null ? _status.remove(id) : _status[id] = text;
      case 'error':
        _blocks.add(_Note('error: ${m['message']}', Colors.red));
      case 'command_end':
        final text = m['text'];
        if (text != null) _blocks.add(_Note('$text', Colors.white));
      case 'turn_end':
        // A cancelled turn already reported `error: cancelled`.
        _busy = false;
    }
  }

  void _submit(String line) {
    final text = line.trim();
    if (text.isEmpty) return;
    _input.clear();
    setState(() {
      _blocks.add(_Note('> $text', Colors.cyan));
      if (text.startsWith('/')) {
        final space = text.indexOf(' ');
        final name = space < 0 ? text.substring(1) : text.substring(1, space);
        final args = space < 0 ? '' : text.substring(space + 1).trim();
        component.send({'type': 'command', 'name': name, 'args': args});
      } else {
        _busy = true;
        component.send({'type': 'prompt', 'text': text});
      }
    });
  }

  bool _onKey(KeyboardEvent event) {
    if (event.logicalKey == LogicalKey.escape || event.matches(LogicalKey.keyC, ctrl: true)) {
      if (_busy) {
        component.send({'type': 'cancel'});
      } else if (event.logicalKey != LogicalKey.escape) {
        (component.onQuit ?? shutdownApp)();
      }
      return true;
    }
    if (event.matches(LogicalKey.tab, shift: true)) {
      final next = (_levels.indexOf('${_model['level']}') + 1) % _levels.length;
      component.send({'type': 'level', 'level': _levels[next]});
      return true;
    }
    if (event.matches(LogicalKey.keyO, ctrl: true)) {
      setState(() => _expanded = !_expanded);
      return true;
    }
    if (event.logicalKey == LogicalKey.pageUp) {
      _scroll.pageUp();
      return true;
    }
    if (event.logicalKey == LogicalKey.pageDown) {
      _scroll.pageDown();
      return true;
    }
    return false;
  }

  @override
  Component build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            itemCount: _blocks.length,
            itemBuilder: (context, i) => _render(_blocks[i]),
          ),
        ),
        const Divider(),
        Row(
          children: [
            Text(_busy ? '… ' : '> ', style: TextStyle(color: Colors.green)),
            Expanded(
              child: TextField(
                controller: _input,
                focused: true,
                placeholder: _busy ? 'working · esc to cancel' : 'prompt, or /command',
                onSubmitted: _submit,
                onKeyEvent: _onKey,
              ),
            ),
          ],
        ),
        const Divider(),
        ..._footer(),
      ],
    );
  }

  /// Line 1: `cwd (branch) • session name`. Line 2: the meter and status
  /// items on the left, `(provider) model • level` on the right.
  List<Component> _footer() {
    final info = component.info;
    final (branch, name) = (info['branch'], info['name']);
    final place = ['${info['cwd']}${branch == null ? '' : ' ($branch)'}', if (name != null) '$name'].join(' • ');
    final meter = _meter;
    final left = [
      if (meter != null) '${meter['used']} / ${meter['limit']} tokens',
      for (final MapEntry(:key, :value) in _status.entries) '$key: $value',
    ].join(' · ');
    final (model, level) = (_model['model'], _model['level']);
    final right = ['(${_model['provider']})${model == null ? '' : ' $model'}', if (level != null) '$level'].join(' • ');
    final style = TextStyle(color: Colors.grey);
    return [
      Row(
        children: [Expanded(child: Text(place, style: style, maxLines: 1))],
      ),
      Row(
        children: [
          Expanded(child: Text(left, style: style, maxLines: 1)),
          Text(' $right', style: style),
        ],
      ),
    ];
  }

  Component _render(_Block block) => switch (block) {
    _Note(:final text, :final color) => Text(text, style: TextStyle(color: color)),
    _Reply(:final text) => MarkdownText('$text'.trimRight()),
    _Tool() => _renderTool(block),
    _Thinking() => _renderThinking(block),
  };

  Component _renderThinking(_Thinking thinking) {
    final lines = '${thinking.text}'.trimRight().split('\n');
    final cut = !_expanded && lines.length > shortResultLines;
    final shown = cut ? lines.take(shortResultLines) : lines;
    final style = TextStyle(color: Colors.grey, fontStyle: FontStyle.italic);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('✻ thinking', style: style),
        for (final line in shown) Text('  $line', style: style),
        if (cut) Text('  … ${lines.length - shortResultLines} more lines (ctrl+o to expand)', style: style),
      ],
    );
  }

  Component _renderTool(_Tool tool) {
    final input = jsonEncode(tool.input);
    final result = tool.result;
    final body = result ?? '${tool.output}'.trimRight();
    final lines = body.isEmpty ? const <String>[] : body.split('\n');
    final cut = !_expanded && lines.length > shortResultLines;
    final shown = cut ? lines.take(shortResultLines) : lines;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '● ${tool.name} $input',
          style: TextStyle(color: Colors.magenta),
          maxLines: _expanded ? null : 1,
        ),
        if (result == null) Text('  running…', style: TextStyle(color: Colors.grey)),
        for (final line in shown) Text('  $line', style: TextStyle(color: tool.isError ? Colors.red : null)),
        if (cut)
          Text(
            '  … ${lines.length - shortResultLines} more lines (ctrl+o to expand)',
            style: TextStyle(color: Colors.grey),
          ),
      ],
    );
  }
}
