import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../bundled.g.dart' show denModules, prelude;
import 'ffi.dart';

/// Serves one host request that [ext] yielded (`op` plus JSON-like `args`).
/// Throw [HostError] to raise a Lua error in the calling extension.
typedef HostHandler = Future<Object?> Function(LuaExtension ext, String op, Map<String, Object?> args);

/// An error the core returns to Lua; the extension sees it as a Lua error.
class HostError implements Exception {
  final String message;
  HostError(this.message);
  @override
  String toString() => message;
}

/// A Lua error, a sandbox limit or a load failure inside an extension.
class LuaError implements Exception {
  final String message;
  LuaError(this.message);
  @override
  String toString() => message;
}

const _memoryLimit = 64 * 1024 * 1024;
const _budgetPerResume = 200 * 1000 * 1000;

/// One extension in its own Lua state: memory cap, instruction budget, safe
/// libraries, and the den prelude. Every call runs in a fresh coroutine; host
/// functions yield a JSON request that [HostHandler] serves.
class LuaExtension {
  final String name;
  final L _state;
  final HostHandler _host;
  bool _closed = false;

  LuaExtension._(this.name, this._state, this._host);

  /// Opens a state, runs the prelude, then runs the extension [source]. [modules] are the texts that its
  /// `require` finds, by name, before those of its collection in [shared]; those of den come on top, and the prefix
  /// `den.` is theirs alone.
  static Future<LuaExtension> load(
    String name,
    String source,
    Map<String, String> modules,
    HostHandler host, {
    Map<String, String> shared = const {},
  }) async {
    final state = den_newstate(_memoryLimit);
    if (state == nullptr) throw LuaError('$name: cannot create a Lua state');
    final ext = LuaExtension._(name, state, host);
    final all = {
      for (final MapEntry(:key, :value) in {...shared, ...modules}.entries)
        if (!key.startsWith('den.')) key: value,
      ...denModules,
    };
    try {
      ext._runPrelude();
      await ext._task({
        'op': 'load',
        'name': name,
        'source': source,
        'modules': all,
        // For the file names in errors.
        'shared': {
          for (final key in shared.keys)
            if (!modules.containsKey(key)) key: true,
        },
      });
    } catch (_) {
      ext.close();
      rethrow;
    }
    return ext;
  }

  /// Calls the Lua function registered as [handler] with [args].
  Future<Object?> call(int handler, List<Object?> args) => _task({'op': 'call', 'handler': handler, 'args': args});

  /// Frees the Lua functions registered as [handlers]: nothing calls them any more.
  void release(Iterable<int> handlers) {
    if (!_closed) _task({'op': 'release', 'handlers': handlers.toList()}).ignore();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    den_close(_state);
  }

  void _runPrelude() {
    using((arena) {
      final (data, len) = _utf8(prelude, arena);
      final status = den_prelude(_state, data, len);
      if (status != luaOk) throw LuaError('$name: prelude failed: ${_stringAt(_state, -1)}');
    });
  }

  Future<Object?> _task(Map<String, Object?> message) async {
    if (_closed) throw LuaError('$name: extension is closed');
    final ref = calloc<Int>();
    final nresults = calloc<Int>();
    final (data, len) = _utf8(jsonEncode(message), calloc);
    L thread = nullptr;
    try {
      thread = den_task(_state, data, len, ref);
      if (thread == nullptr) throw LuaError('$name: out of memory');
      var status = den_resume(_state, thread, nullptr, 0, _budgetPerResume, nresults);
      while (status == luaYield) {
        final Map<String, Object?> request;
        try {
          request = jsonDecode(_stringAt(thread, -1) ?? '{}') as Map<String, Object?>;
        } catch (e) {
          throw LuaError('$name: bad request yielded by Lua: $e');
        }
        final reply = await _serve(request);
        if (_closed) throw LuaError('$name: extension closed while a call was running');
        status = using((arena) {
          final (replyData, replyLen) = _utf8(jsonEncode(reply), arena);
          return den_resume(_state, thread, replyData, replyLen, _budgetPerResume, nresults);
        });
      }
      if (status != luaOk) throw LuaError(_stringAt(thread, -1) ?? '$name: Lua error (status $status)');
      final result = jsonDecode(_stringAt(thread, -1)!) as Map<String, Object?>;
      if (result['error'] != null) throw LuaError(result['error'] as String);
      return result['value'];
    } finally {
      if (thread != nullptr && !_closed) {
        den_release(_state, thread, ref.value);
      }
      calloc
        ..free(ref)
        ..free(nresults)
        ..free(data);
    }
  }

  Future<Map<String, Object?>> _serve(Map<String, Object?> request) async {
    try {
      final args = (request['args'] as Map?)?.cast<String, Object?>() ?? {};
      return {'value': await _host(this, request['op'] as String, args)};
    } on HostError catch (e) {
      return {'error': e.message};
    } catch (e) {
      // Any other failure (a cast, a bad header, a late field) is an error value for Lua.
      return {'error': '${request['op']}: $e'};
    }
  }
}

(Pointer<Char>, int) _utf8(String text, Allocator allocator) {
  final bytes = utf8.encode(text);
  final data = allocator<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  data.asTypedList(bytes.length).setAll(0, bytes);
  return (data.cast(), bytes.length);
}

/// Reads a string value without conversion (converting can raise a Lua error).
String? _stringAt(L state, int index) {
  if (lua_gettop(state) == 0 || lua_type(state, index) != 4 /* LUA_TSTRING */ ) return null;
  final len = calloc<Size>();
  try {
    final data = lua_tolstring(state, index, len);
    return utf8.decode(data.cast<Uint8>().asTypedList(len.value), allowMalformed: true);
  } finally {
    calloc.free(len);
  }
}
