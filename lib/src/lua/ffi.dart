// Bindings to the native library that hook/build.dart compiles: vendored Lua 5.4
// plus native/den_shim.c. Only the shim calls that cannot raise a Lua error
// outside a protected call are used here.
@DefaultAsset('package:den/src/lua/ffi.dart')
// ignore_for_file: non_constant_identifier_names
library;

import 'dart:ffi';

final class LuaState extends Opaque {}

typedef L = Pointer<LuaState>;

const luaOk = 0;
const luaYield = 1;
const luaErrRun = 2;
const luaErrSyntax = 3;
const luaErrMem = 4;

@Native<L Function(Size)>()
external L den_newstate(int memoryLimit);
@Native<Void Function(L, LongLong)>()
external void den_set_budget(L state, int instructions);
@Native<Size Function(L)>()
external int den_memory_used(L state);
@Native<Void Function(L)>()
external void den_close(L state);
@Native<Int Function(L, Pointer<Char>, Size)>()
external int den_prelude(L state, Pointer<Char> data, int len);
@Native<L Function(L, Pointer<Char>, Size, Pointer<Int>)>()
external L den_task(L state, Pointer<Char> data, int len, Pointer<Int> ref);
@Native<Int Function(L, L, Pointer<Char>, Size, LongLong, Pointer<Int>)>()
external int den_resume(L state, L thread, Pointer<Char> data, int len, int budget, Pointer<Int> nresults);
@Native<Void Function(L, L, Int)>()
external void den_release(L state, L thread, int ref);

/// With 1, each process that den starts gets a session of its own, without the terminal of den. Returns the old value.
@Native<Int Function(Int)>()
external int den_own_session(int on);

@Native<Int Function(L)>()
external int lua_gettop(L state);
@Native<Int Function(L, Int)>()
external int lua_type(L state, int index);
@Native<Pointer<Char> Function(L, Int, Pointer<Size>)>()
external Pointer<Char> lua_tolstring(L state, int index, Pointer<Size> len);
