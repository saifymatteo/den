import 'dart:async';

import '../lua/host.dart';
import 'extensions.dart';
import 'given.dart' show asList;
import 'hooks.dart';
import 'host_functions.dart';

/// A tool call `{id, name, input}`. One that a tool made also has `parent`, the id of the call of that tool.
typedef ToolCallData = Map<String, Object?>;

/// The result `{content, is_error, images}` of a call.
typedef ToolResultData = Map<String, Object?>;

/// The tool calls that run now. A tool can make **inner calls** while its own call runs (ADR 0040).
class RunningCalls {
  final _running = <Object?, _RunningCall>{};

  /// Runs [tool] for the call [id] and returns its result. Waits for the inner calls that the tool left behind, so
  /// none goes on after the call that made it. [parent] is the id of the outer call when [id] is an inner one.
  Future<ToolResultData> run(Tool tool, Object? input, Object? id, {Object? parent}) async {
    final call = _running[id] = _RunningCall(tool.run.extension);
    final ToolResultData result;
    try {
      result = await callTool(tool, input, id, parent);
    } finally {
      _running.remove(id);
    }
    await Future.wait(call.inner);
    return result;
  }

  /// Makes the inner calls `args.calls` of [request], a list of `{name, input}`, all at the same time. [runCall] runs
  /// one. Returns the results in the same order. Throws [HostError] when the call `args.id` is not one that runs in
  /// the extension that asks.
  Future<List<ToolResultData>> runInner(
    HostCall request,
    Future<ToolResultData> Function(ToolCallData call) runCall,
  ) async {
    final id = request.args['id'];
    final outer = _running[id];
    if (outer == null || outer.extension != request.ext) throw HostError('call.run: this tool call is over');
    final given = asList(request.args['calls']) ?? (throw _wrongCall);
    final calls = [for (final call in given) _checked(call)];
    final results = Future.wait([
      for (final call in calls) runCall({'id': '$id.${++outer.count}', ...call, 'parent': id}),
    ]);
    outer.inner.add(results.then<void>((_) {}, onError: (_) {}));
    return results;
  }
}

class _RunningCall {
  /// The extension of the tool.
  final LuaExtension extension;

  /// How many inner calls it made.
  var count = 0;

  /// Each ends with its inner calls, and never fails.
  final inner = <Future<void>>[];

  _RunningCall(this.extension);
}

final _wrongCall = HostError('call.run: a call needs a name, a text, and its input must be a table with names');

Map<String, Object?> _checked(Object? call) {
  if (call is! Map) throw _wrongCall;
  final (name, input) = (call['name'], call['input'] ?? const <String, Object?>{});
  if (name is! String || input is! Map) throw _wrongCall;
  return {'name': name, 'input': input};
}
