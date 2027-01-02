import 'dart:async';

import '../core/core.dart';
import '../core/shown_image.dart';
import 'rpc.dart';

/// Why a prompt needs a provider, for a user who sees no terminal.
const _noProvider =
    'den has no model yet. In a terminal, run `claude auth login`, or add a provider to ~/.den/providers.json. '
    'Then run `den` there and choose a model with /model. After that, open a new chat here.';

/// Why a reply can stop before its end, by the same name in den and ACP.
const _stopReasons = {'max_tokens', 'refusal'};

/// One chat of the editor: a client of its own [Core]. It turns the messages of the core into updates of ACP.
class Chat {
  /// [_messages] are all that [_core] sent from its start on. It keeps them until [start].
  Chat(
    this._core,
    this._messages, {
    required void Function(Map<String, Object?> update) update,
    required void Function(String) warn,
  }) : _update = update,
       _warn = warn;

  final Core _core;
  final Stream<Map<String, Object?>> _messages;
  StreamSubscription<void>? _listening;
  final void Function(Map<String, Object?> update) _update;

  /// Takes the errors that are not the end of a turn. ACP has no place for them.
  final void Function(String message) _warn;

  /// The prompts without an answer, oldest first.
  final _prompts = <_Prompt>[];

  /// Whether a turn runs. An extension can start one too.
  var _inTurn = false;

  /// Whether the core has a provider for the next turn.
  var _hasProvider = false;

  /// Why the turn that ends now failed.
  String? _failure;

  /// Starts to send updates.
  void start() => _listening ??= _messages.listen(_received);

  /// Sends [text] to the core and returns why its turn stopped, when it did. A prompt during a turn joins that turn.
  Future<String> prompt(String text) {
    final prompt = _Prompt(text);
    _prompts.add(prompt);
    _core.send({'type': 'prompt', 'text': text});
    return prompt.stopReason.future;
  }

  /// Stops the turn and takes back the prompts that wait for one.
  void cancel() {
    for (final prompt in _prompts) {
      prompt.cancelled = true;
      _core.send({'type': 'take_back'});
    }
    _core.send({'type': 'cancel'});
  }

  /// Stops the turn and frees all that the chat holds.
  Future<void> close() async {
    cancel();
    await _core.terminate();
    // Work that den gave up on can still send. The editor must get nothing after the answer.
    await _listening?.cancel();
    for (final prompt in _prompts) {
      prompt.stopReason.complete('cancelled');
    }
    _prompts.clear();
  }

  void _received(Map<String, Object?> message) {
    switch (message) {
      case {'type': 'text_delta', 'text': final String text}:
        _chunk('agent_message_chunk', text);
      case {'type': 'thinking_delta', 'text': final String text}:
        _chunk('agent_thought_chunk', text);
      case {'type': 'shown_image'}:
        // A paragraph of its own: the editor joins the chunks of a reply.
        _chunk('agent_message_chunk', '\n\n${shownImageLine(message)}\n\n');
      case {'type': 'tool_call', 'id': final id, 'name': final name, 'input': final input}:
        _update({
          'sessionUpdate': 'tool_call',
          'toolCallId': id,
          'title': name,
          'status': 'in_progress',
          'rawInput': input,
        });
      case {'type': 'tool_result', 'id': final id, 'is_error': final bool isError}:
        _update({'sessionUpdate': 'tool_call_update', 'toolCallId': id, 'status': isError ? 'failed' : 'completed'});
      case {'type': 'prompt'}:
        _inTurn = true;
        final waiting = _prompts.where((p) => !p.taken);
        // An extension can send a prompt of its own. It can also take over one, and then the label is the text before.
        final taken = message['from'] == null ? waiting : waiting.where((p) => p.text == message['label']);
        taken.firstOrNull?.taken = true;
      case {'type': 'session' || 'model'}:
        _hasProvider = message['provider'] != null;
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

  void _chunk(String kind, String text) => _update({
    'sessionUpdate': kind,
    'content': {'type': 'text', 'text': text},
  });

  /// Answers the prompts that the turn took. The turn of an extension can end while a prompt still waits for its own.
  void _endTurn(Object? stopReason) {
    // A turn that fails at its start does not say which prompt it took.
    if (!_inTurn) _prompts.firstOrNull?.taken = true;
    final failure = _hasProvider ? _failure : _noProvider;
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
