import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/control_characters.dart' show controlCharacters;

/// Tells the terminal what den does, so a terminal app such as the Herdr GUI
/// shows den like any other agent. All three are escape sequences that a
/// terminal without support ignores:
///
/// - the window title: `den - <session name> - <folder>`;
/// - the state, with the Program Status Protocol (OSC 7501): `idle`,
///   `working`, `done` or `error`, and `blocked` while a form waits for the
///   user. The message is the session name, or the first line of the error;
///   never a prompt, a reply or a question;
/// - the command that reopens the session after the terminal restarts, with
///   the Program Resume Protocol (OSC 7577). Only when the terminal gave a
///   [token].
///
/// It sits between the TUI and the core: it sees each client message in
/// [sent] and each core message in [received].
class ProgramStatus {
  /// [info] is the `session` message den starts with. [resumeCommand] gives
  /// the command that reopens the session with an id.
  ProgramStatus({
    required this.write,
    required Map<String, Object?> info,
    required this.resumeCommand,
    required this.pid,
    this.token,
  }) {
    _showSession(info);
  }

  final void Function(String data) write;
  final List<String> Function(String id) resumeCommand;
  final int pid;

  /// `OSC7577_TOKEN`, which proves that a resume report comes from den.
  final String? token;

  String? _name;
  String _folder = '';

  /// Prompts and `/compact` commands that have not ended: a prompt sent
  /// during a turn waits for it.
  int _running = 0;
  bool _cancelled = false;
  String? _lastError;
  bool _closed = false;

  /// The ids of the open forms.
  final _forms = <Object?>{};

  void sent(Map<String, Object?> m) {
    switch (m) {
      case {'type': 'prompt'} || {'type': 'command', 'name': 'compact'}:
        _running++;
        _lastError = null;
        _report('working', _name);
      case {'type': 'cancel'}:
        _cancelled = true;
    }
  }

  void received(Map<String, Object?> m) {
    switch (m) {
      case {'type': 'session'}:
        _showSession(m);
      case {'type': 'name'}:
        _name = m['name'] as String?;
        _title();
      // A prompt of an extension was not in [sent]; a steered one gets no turn_end.
      // One with `received` has a `from` too, but a client sent it.
      case {'type': 'prompt', 'from': _, 'steered': false} when m['received'] != true:
        _running++;
        _lastError = null;
        _report('working', _name);
      case {'type': 'prompt', 'steered': true} when !m.containsKey('from') || m['received'] == true:
        if (_running > 1) _running--;
      case {'type': 'form'}:
        _forms.add(m['id']);
        if (_forms.length == 1) _reportWait();
      case {'type': 'form_closed'}:
        // The user was here, so a turn that ended meanwhile is no news.
        if (_forms.remove(m['id'])) _running > 0 ? _report('working', _name) : _report('idle');
      case {'type': 'taken_back', 'text': String _}:
        if (_running > 0 && --_running == 0) _report('idle');
      // The cancel of a form stops the turn too, without the message `cancel`.
      case {'type': 'error', 'message': 'cancelled', 'ends_turn': true}:
        _cancelled = true;
      case {'type': 'error'}:
        _lastError = '${m['message']}';
      case {'type': 'turn_end'}:
        // A turn that failed has no text. A cancel is not a failure.
        final failed = m['text'] == null;
        if (_cancelled) {
          _ended('idle');
        } else {
          failed ? _ended('error', _lastError) : _ended('done', _name);
        }
      case {'type': 'command_end', 'name': 'compact'}:
        _ended('idle');
    }
  }

  /// The user quits: removes the state, the resume command and the title. Not
  /// for a signal, where the terminal needs the resume command.
  void quit() {
    if (_closed) return;
    _osc('7501;state=clear');
    _resume('clear=1');
    _osc('2;');
    _closed = true;
  }

  void _showSession(Map<String, Object?> info) {
    final cwd = '${info['cwd']}';
    _name = info['name'] as String?;
    _folder = cwd.split(RegExp(r'[/\\]')).lastWhere((part) => part.isNotEmpty, orElse: () => cwd);
    _title();
    _forms
      ..clear()
      ..addAll([for (final form in (info['forms'] as List?) ?? const []) (form as Map)['id']]);
    _forms.isEmpty ? _report('idle') : _reportWait();
    final argv = resumeCommand('${info['id']}').map(_base64).join(',');
    _resume('argv=$argv:cwd=${_base64(cwd)}');
  }

  void _ended(String state, [String? message]) {
    if (_running > 0) _running--;
    _cancelled = false;
    _lastError = null;
    _running > 0 ? _report('working', _name) : _report(state, message);
  }

  void _title() => _osc('2;${['den', ?_name, _folder].map(_oneLine).join(' - ')}');

  /// As pi reports a question: the Herdr GUI then lists den as `blocked`.
  void _reportWait() => _osc('7501;state=blocked:app=den:kind=question:msg=${_base64('Waiting for your answer')}');

  /// Reports nothing while a form is open: that den waits for the user comes first.
  void _report(String state, [String? message]) {
    if (_forms.isNotEmpty) return;
    final msg = message == null ? '' : ':msg=${_base64(_oneLine(message))}';
    _osc('7501;state=$state:app=den$msg');
  }

  /// Sends a resume report. The terminal drops a report that is too long, so
  /// a `clear` replaces it: the command of an earlier session would be wrong.
  void _resume(String pairs) {
    final token = this.token;
    if (token == null || token.isEmpty) return;
    final seconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    String signed(String pairs) {
      final body = 'pid=$pid:time=$seconds:$pairs';
      return '7577;$body:mac=${sha256.convert(utf8.encode('$body:$token'))}';
    }

    final report = signed(pairs);
    _osc(report.length <= _maxResume ? report : signed('clear=1'));
  }

  /// A terminal must accept 2048 bytes, with the 4 bytes around the report.
  static const _maxResume = 2048 - 4;

  /// Terminals drop a status message over 2048 bytes; 200 characters fill a line.
  static const _maxText = 200;

  /// The first line of [text] without control characters, which could end
  /// the sequence early.
  static String _oneLine(String text) {
    final line = text.trim().split(RegExp(r'[\r\n]')).first.replaceAll(controlCharacters, '');
    return String.fromCharCodes(line.runes.take(_maxText));
  }

  static String _base64(String text) => base64.encode(utf8.encode(text));

  void _osc(String body) {
    if (!_closed) write('\x1b]$body\x1b\\');
  }
}
