import 'dart:async';
import 'dart:convert';

import '../core/core.dart';
import '../core/shown_image.dart';
import 'chat_options.dart';
import 'rpc.dart';
import 'tool_calls.dart';

/// Why a prompt needs a provider, for a user who sees no terminal.
const _noProvider =
    'den has no model yet. Choose one in the list of models of this chat. If the list has none that works: '
    'In a terminal, run `claude auth login`, or add a provider to ~/.den/providers.json. Then open a new chat here.';

/// Why a reply can stop before its end, by the same name in den and ACP.
const _stopReasons = {'max_tokens', 'refusal'};

/// One chat of the editor: a client of its own [Core]. It turns the messages of the core into updates of ACP.
class Chat {
  /// A chat in the directory [cwd]. [warn] takes the errors that are not the end of a turn: ACP has no place for them.
  Chat(
    String cwd, {
    required void Function(Map<String, Object?> update) update,
    required void Function(String message) warn,
  }) : _send = update,
       _warn = warn {
    _tools = ToolCalls(cwd, (id) => core.log.imageData(id), _update);
  }

  /// The id of its session.
  late final String id;

  /// The core of this chat. It sends its first messages to [received] before it has started.
  late final Core core;

  final void Function(Map<String, Object?> update) _send;

  /// The updates from before [start]. Null after it: then each goes out at once, so no answer overtakes it.
  List<Map<String, Object?>>? _held = [];
  late final ToolCalls _tools;
  final void Function(String message) _warn;
  var _closed = false;

  /// The prompts without an answer, oldest first.
  final _prompts = <_Prompt>[];

  /// Whether a turn runs. An extension can start one too.
  var _inTurn = false;

  late final _options = ChatOptions((message) => core.send(message));

  /// The options that the editor has, as JSON.
  String? _shownOptions;

  /// Why the turn that ends now failed.
  String? _failure;

  /// The editor knows the chat now: sends the updates so far. A later call does nothing.
  void start() {
    final held = _held;
    _held = null;
    if (_closed || held == null) return;
    held.forEach(_send);
    _sendOptions();
  }

  /// The options of the chat, for an answer to the editor.
  List<Object?> get options {
    final options = _options.toJson();
    _shownOptions = jsonEncode(options);
    return options;
  }

  /// Sets the option [id] to [value] from the next turn. Throws [RpcError].
  void setOption(String id, Object? value) => _options.set(id, value);

  /// Tells the editor about the options when they changed. Before [start], the answer to `session/new` has them.
  void _sendOptions() {
    if (_held != null || jsonEncode(_options.toJson()) == _shownOptions) return;
    _update({'sessionUpdate': 'config_option_update', 'configOptions': options});
  }

  void _update(Map<String, Object?> update) {
    final held = _held;
    held == null ? _send(update) : held.add(update);
  }

  /// Sends [text] to the core and returns why its turn stopped, when it did. A prompt during a turn joins that turn.
  Future<String> prompt(String text) {
    final prompt = _Prompt(text);
    _prompts.add(prompt);
    core.send({'type': 'prompt', 'text': text});
    return prompt.stopReason.future;
  }

  /// Stops the turn and takes back the prompts that wait for one.
  void cancel() {
    for (final prompt in _prompts) {
      prompt.cancelled = true;
      core.send({'type': 'take_back'});
    }
    core.send({'type': 'cancel'});
  }

  /// Stops the turn and frees all that the chat holds.
  Future<void> close() async {
    cancel();
    await core.terminate();
    // Work that den gave up on can still send. The editor must get nothing after the answer.
    _closed = true;
    _tools.close();
    for (final prompt in _prompts) {
      prompt.stopReason.complete('cancelled');
    }
    _prompts.clear();
  }

  /// Handles a [message] of the core at once: a tool call must see its file before the tool changes it.
  void received(Map<String, Object?> message) {
    if (_closed) return;
    switch (message) {
      case {'type': 'text_delta', 'text': final String text}:
        _chunk('agent_message_chunk', text);
      case {'type': 'thinking_delta', 'text': final String text}:
        _chunk('agent_thought_chunk', text);
      case {'type': 'shown_image'}:
        // A paragraph of its own: the editor joins the chunks of a reply.
        _chunk('agent_message_chunk', '\n\n${shownImageLine(message)}\n\n');
      case {'type': 'tool_call', 'id': final String id, 'name': final String name, 'input': final input}:
        _tools.start(id, name, input);
      case {'type': 'tool_output', 'id': final String id, 'text': final String text}:
        _tools.output(id, text);
      case {
        'type': 'tool_result',
        'id': final String id,
        'content': final String content,
        'is_error': final bool isError,
      }:
        _tools.end(id, content, isError: isError, images: message['images']);
      case {'type': 'prompt'}:
        _inTurn = true;
        final waiting = _prompts.where((p) => !p.taken);
        // An extension can send a prompt of its own. It can also take over one, and then the label is the text before.
        final taken = message['from'] == null ? waiting : waiting.where((p) => p.text == message['label']);
        taken.firstOrNull?.taken = true;
      case {'type': 'session', 'meter': final Map<String, Object?> meter}:
        _options.received(message);
        _sendOptions();
        _showMeter(meter);
        if (message['name'] case final String name) _showTitle(name);
      case {'type': 'model' || 'models'}:
        _options.received(message);
        _sendOptions();
      case {'type': 'loaded'}:
        // A reload can bring other providers.
        core.send({'type': 'models'});
      case {'type': 'meter'}:
        _showMeter(message);
      case {'type': 'name', 'name': final String name}:
        _showTitle(name);
      case {'type': 'taken_back', 'text': String _}:
        final prompt = _prompts.lastWhere((p) => p.cancelled && !p.taken);
        _prompts.remove(prompt);
        prompt.stopReason.complete('cancelled');
      case {'type': 'error', 'message': final String text}:
        message['ends_turn'] == true ? _failure = text : _warn(text);
      case {'type': 'turn_end'}:
        _endTurn(message['stop_reason']);
    }
  }

  /// Shows how full the context is. ACP needs its size. For a model whose size den does not know,
  /// the editor keeps the last one.
  void _showMeter(Map<String, Object?> meter) {
    if (meter case {'used': final int used, 'limit': final int limit} when limit > 0) {
      _update({'sessionUpdate': 'usage_update', 'used': used, 'size': limit});
    }
  }

  void _showTitle(String name) => _update({'sessionUpdate': 'session_info_update', 'title': name});

  void _chunk(String kind, String text) => _update({
    'sessionUpdate': kind,
    'content': {'type': 'text', 'text': text},
  });

  /// Answers the prompts that the turn took. The turn of an extension can end while a prompt still waits for its own.
  void _endTurn(Object? stopReason) {
    _tools.endTurn(_failure);
    // A turn that fails at its start does not say which prompt it took.
    if (!_inTurn) _prompts.firstOrNull?.taken = true;
    final failure = _options.hasProvider ? _failure : _noProvider;
    for (final prompt in _prompts.where((p) => p.taken)) {
      if (prompt.cancelled) {
        prompt.stopReason.complete('cancelled');
      } else if (failure != null) {
        prompt.stopReason.completeError(RpcError.internal(failure));
      } else {
        // The other reasons of a provider have no name in ACP.
        prompt.stopReason.complete(stopReason is String && _stopReasons.contains(stopReason) ? stopReason : 'end_turn');
      }
    }
    _prompts.removeWhere((p) => p.taken);
    _inTurn = false;
    _failure = null;
  }
}

/// A prompt of the editor that waits for the end of its turn.
class _Prompt {
  _Prompt(this.text);

  final String text;
  final stopReason = Completer<String>();

  /// Whether a turn has it.
  var taken = false;

  /// Whether the editor stopped it.
  var cancelled = false;
}
