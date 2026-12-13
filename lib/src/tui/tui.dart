import 'dart:async';
import 'dart:convert';

import 'package:nocterm/nocterm.dart';

/// Lines of a tool result shown before it is cut.
const shortResultLines = 4;

/// The terminal client. It knows the core only through the client protocol:
/// it reads [messages], writes with [send], and starts from [info] (the
/// `session` message).
///
/// Keys: Enter sends, Shift+Enter or Ctrl+J adds a line, Esc cancels the
/// turn, Ctrl+C clears the input and a second Ctrl+C in a row quits,
/// Ctrl+D on an empty input quits, Ctrl+O expands or cuts the tool results,
/// PageUp/PageDown scroll.
class DenTui extends StatefulComponent {
  const DenTui({super.key, required this.messages, required this.send, required this.info, this.onQuit});

  final Stream<Map<String, Object?>> messages;
  final void Function(Map<String, Object?> message) send;
  final Map<String, Object?> info;

  /// Called on the second Ctrl+C in a row, or on Ctrl+D when the input is
  /// empty. Default: [shutdownApp].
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

  /// The last key was Ctrl+C: a second one in a row exits.
  bool _ctrlC = false;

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
    final ctrlCBefore = _ctrlC;
    _ctrlC = event.matches(LogicalKey.keyC, ctrl: true);
    if (_ctrlC) {
      ctrlCBefore ? (component.onQuit ?? shutdownApp)() : _input.clear();
      return true;
    }
    if (event.matches(LogicalKey.keyD, ctrl: true)) {
      if (_input.text.isEmpty) (component.onQuit ?? shutdownApp)();
      return true;
    }
    if (event.logicalKey == LogicalKey.escape) {
      if (_busy) component.send({'type': 'cancel'});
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
        Row(
          children: [
            Text(_busy ? '… ' : '> ', style: TextStyle(color: Colors.green)),
            Expanded(
              child: TextField(
                // Nocterm 0.9.0 lays out the placeholder but its setter only
                // repaints, so a new placeholder needs a new field (#23).
                key: ValueKey(_busy),
                controller: _input,
                focused: true,
                // No line limit: the input grows to show every line.
                maxLines: null,
                placeholder: _busy ? 'working · esc to cancel' : 'prompt, or /command',
                onSubmitted: _submit,
                onKeyEvent: _onKey,
              ),
            ),
          ],
        ),
        Text(_statusLine(), style: TextStyle(color: Colors.grey)),
      ],
    );
  }

  String _statusLine() {
    final meter = _meter;
    return [
      if (meter != null) '${meter['used']} / ${meter['limit']} tokens',
      for (final MapEntry(:key, :value) in _status.entries) '$key: $value',
      'ctrl+o expand',
    ].join(' · ');
  }

  Component _render(_Block block) => switch (block) {
    _Note(:final text, :final color) => Text(text, style: TextStyle(color: color)),
    _Reply(:final text) => Text('$text'),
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
