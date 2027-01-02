import 'dart:async';

import '../core/core.dart';
import 'rpc.dart';

/// Why a prompt needs a provider, for a user who sees no terminal.
const _noProvider =
    'den has no model yet. In a terminal, run `claude auth login`, or add a provider to ~/.den/providers.json. '
    'Then run `den` there and choose a model with /model. After that, open a new chat here.';

/// One chat of the editor: a client of its own [Core]. It turns the messages of the core into updates of ACP.
class Chat {
  Chat(this._core, {required void Function(Map<String, Object?> update) update, required void Function(String) warn})
    : id = _core.info['id']! as String,
      _update = update,
      _warn = warn {
    _core.messages.listen(_received);
  }

  final Core _core;
  final String id;
  final void Function(Map<String, Object?> update) _update;

  /// Takes the errors that are not the end of a turn. ACP has no place for them.
  final void Function(String message) _warn;

  /// The prompts without an answer, oldest first.
  final _prompts = <_Prompt>[];

  /// Whether a turn runs. An extension can start one too.
  var _inTurn = false;

  /// Why the turn that ends now failed.
  String? _failure;

  /// Sends [text] to the core and returns why its turn stopped, when it did. A prompt during a turn joins that turn.
  Future<String> prompt(String text) {
    final prompt = _Prompt();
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
        // An extension can send a prompt of its own, or take over one of the user.
        if (message['from'] == null || message['received'] == true) {
          _prompts.where((p) => !p.taken).firstOrNull?.taken = true;
        }
      case {'type': 'taken_back', 'text': String _}:
        final prompt = _prompts.lastWhere((p) => p.cancelled && !p.taken);
        _prompts.remove(prompt);
        prompt.stopReason.complete('cancelled');
      case {'type': 'error', 'message': final String text}:
        message['ends_turn'] == true ? _failure = text : _warn(text);
      case {'type': 'turn_end'}:
        _endTurn();
    }
  }

  void _chunk(String kind, String text) => _update({
    'sessionUpdate': kind,
    'content': {'type': 'text', 'text': text},
  });

  /// Answers the prompts that the turn took. The turn of an extension can end while a prompt still waits for its own.
  void _endTurn() {
    // A turn that fails at its start does not say which prompt it took.
    if (!_inTurn) _prompts.firstOrNull?.taken = true;
    final failure = _core.info['provider'] == null ? _noProvider : _failure;
    for (final prompt in _prompts.where((p) => p.taken)) {
      if (prompt.cancelled) {
        prompt.stopReason.complete('cancelled');
      } else if (failure != null) {
        prompt.stopReason.completeError(RpcError.internal(failure));
      } else {
        prompt.stopReason.complete('end_turn');
      }
    }
    _prompts.removeWhere((p) => p.taken);
    _inTurn = false;
    _failure = null;
  }
}

/// A prompt of the editor that waits for the end of its turn.
class _Prompt {
  final stopReason = Completer<String>();

  /// Whether a turn has it.
  var taken = false;

  /// Whether the editor stopped it.
  var cancelled = false;
}
