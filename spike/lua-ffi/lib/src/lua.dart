// Minimal Lua 5.4 bindings for the spike. Asset built by hook/build.dart.
@DefaultAsset('package:lua_ffi_spike/src/lua.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

final class LuaState extends Opaque {}

typedef L = Pointer<LuaState>;

const luaOk = 0;
const luaYield = 1;
const luaErrRun = 2;
const luaErrSyntax = 3;
const luaErrMem = 4;
const luaMultRet = -1;

@Native<L Function(Size)>()
external L den_newstate(int memoryLimit);
@Native<Void Function(L, LongLong)>()
external void den_set_budget(L state, int instructions);
@Native<Size Function(L)>()
external int den_memory_used(L state);
@Native<Void Function(L)>()
external void den_close(L state);

@Native<Int Function(L, Pointer<Char>)>()
external int luaL_loadstring(L state, Pointer<Char> source);
@Native<Int Function(L, Int, Int, Int, IntPtr, Pointer<Void>)>()
external int lua_pcallk(L state, int nargs, int nresults, int msgh, int ctx, Pointer<Void> k);
@Native<L Function(L)>()
external L lua_newthread(L state);
@Native<Int Function(L, L, Int, Pointer<Int>)>()
external int lua_resume(L state, L from, int nargs, Pointer<Int> nresults);
@Native<Int Function(L)>()
external int lua_gettop(L state);
@Native<Void Function(L, Int)>()
external void lua_settop(L state, int index);
@Native<Int Function(L, Pointer<Char>)>()
external int lua_getglobal(L state, Pointer<Char> name);
@Native<Void Function(L, LongLong)>()
external void lua_pushinteger(L state, int value);
@Native<Void Function(L, Int)>()
external void lua_pushboolean(L state, int value);
@Native<Pointer<Char> Function(L, Pointer<Char>)>()
external Pointer<Char> lua_pushstring(L state, Pointer<Char> value);
@Native<LongLong Function(L, Int, Pointer<Int>)>()
external int lua_tointegerx(L state, int index, Pointer<Int> isnum);
@Native<Pointer<Char> Function(L, Int, Pointer<Size>)>()
external Pointer<Char> lua_tolstring(L state, int index, Pointer<Size> len);

int luaPcall(L s, int nargs, int nresults) => lua_pcallk(s, nargs, nresults, 0, 0, nullptr);

void luaPop(L s, int n) => lua_settop(s, -n - 1);

String? luaToString(L s, int index) {
  final p = lua_tolstring(s, index, nullptr);
  return p == nullptr ? null : p.cast<Utf8>().toDartString();
}

void luaPushString(L s, String value) {
  final p = value.toNativeUtf8();
  lua_pushstring(s, p.cast());
  malloc.free(p);
}

/// Loads [source] on [s]; returns null on success or the error message.
String? luaLoad(L s, String source) {
  final p = source.toNativeUtf8();
  final status = luaL_loadstring(s, p.cast());
  malloc.free(p);
  if (status == luaOk) return null;
  final message = luaToString(s, -1);
  luaPop(s, 1);
  return message;
}
