/* Sandbox helpers that must run in C: Lua errors use longjmp, which must not
 * cross Dart frames. Dart only calls these; Lua never calls back into Dart.
 * Every call that can allocate runs inside lua_pcall, so even an out-of-memory
 * error stays in Lua. Data crosses the boundary only as strings (JSON).
 *
 * The code of an extension runs only in tasks (den_resume), where a count hook
 * keeps the instruction budget. The main state has no hook, so nothing here may
 * call that code there: no global lookups (_G can have a metatable), and no
 * finalizers, which Lua runs with the hooks off.
 *
 * The hook counts Lua instructions, and a call of a C function counts as one.
 * A pattern can backtrack for minutes in one call, so lstrlib.c has a change of
 * den: it also takes each compared character from the budget (den_charge). */
#include <stdio.h>
#include <stdlib.h>
#ifndef _WIN32
#include <pthread.h>
#include <unistd.h>
#endif

#include "lua.h"

#include "lauxlib.h"
#include "lstate.h" /* internal: the fields that charge changes */
#include "lualib.h"

#ifdef _WIN32
#define DEN_API __declspec(dllexport)
#else
#define DEN_API __attribute__((visibility("default")))
#endif

#define HOOK_EVERY 1000

typedef struct {
  size_t used;
  size_t limit;
  long long budget; /* instructions left; refilled by den_set_budget */
} DenLimits;

/* Allocator that refuses to grow past the limit; Lua turns NULL into LUA_ERRMEM. */
static void *limited_alloc(void *ud, void *ptr, size_t osize, size_t nsize) {
  DenLimits *lim = (DenLimits *)ud;
  size_t old = ptr ? osize : 0;
  if (nsize == 0) {
    lim->used -= old;
    free(ptr);
    return NULL;
  }
  if (nsize > old && lim->used + (nsize - old) > lim->limit) return NULL;
  void *block = realloc(ptr, nsize);
  if (block) lim->used = lim->used - old + nsize;
  return block;
}

static void budget_hook(lua_State *L, lua_Debug *ar);

static void charge(lua_State *L, int instructions) {
  void *ud;
  lua_getallocf(L, &ud);
  DenLimits *lim = (DenLimits *)ud;
  lim->budget -= instructions;
  if (lim->budget <= 0) {
    /* A pcall may swallow this error; fire again on the next instruction so
     * the error also escapes outside any pcall. */
    lua_sethook(L, budget_hook, LUA_MASKCOUNT, 1);
    /* Lua runs a hook with the hooks off, and an error that leaves the hook
     * keeps them off for the message handler of xpcall and, in a coroutine that
     * ends with it, for __close. Code there would have no budget. So turn the
     * hooks on again, and call no handler: it could not run one instruction. */
    L->allowhook = 1;
    L->errfunc = 0;
    luaL_error(L, "instruction budget exceeded");
  }
}

static void budget_hook(lua_State *L, lua_Debug *ar) {
  (void)ar;
  charge(L, HOOK_EVERY);
}

/* Called by lstrlib.c. The main state has no hook and no budget. */
void den_charge(lua_State *L, int steps) {
  if (lua_gethook(L) == budget_hook) charge(L, steps);
}

/* setmetatable of Lua without __gc: Lua calls finalizers with the hooks off,
 * in any thread, so an endless one would hang den. */
static int safe_setmetatable(lua_State *L) {
  int type = lua_type(L, 2);
  luaL_checktype(L, 1, LUA_TTABLE);
  luaL_argexpected(L, type == LUA_TNIL || type == LUA_TTABLE, 2, "nil or table");
  if (type == LUA_TTABLE) {
    lua_pushliteral(L, "__gc");
    if (lua_rawget(L, 2) != LUA_TNIL) return luaL_error(L, "__gc is not available in den");
  }
  if (luaL_getmetafield(L, 1, "__metatable") != LUA_TNIL)
    return luaL_error(L, "cannot change a protected metatable");
  lua_settop(L, 2);
  lua_setmetatable(L, 1);
  return 1;
}

/* `print` for stderr: stdout belongs to the client, such as the messages of ACP or the answer of `den -p`. */
static int print_to_stderr(lua_State *L) {
  int count = lua_gettop(L);
  for (int i = 1; i <= count; i++) {
    size_t length;
    const char *text = luaL_tolstring(L, i, &length);
    if (i > 1) fputc('\t', stderr);
    fwrite(text, 1, length, stderr);
    lua_pop(L, 1);
  }
  fputc('\n', stderr);
  fflush(stderr);
  return 0;
}

/* New state with a memory cap and only the safe standard libraries. */
DEN_API lua_State *den_newstate(size_t memory_limit) {
  DenLimits *lim = calloc(1, sizeof(DenLimits));
  if (!lim) return NULL;
  lim->limit = memory_limit;
  lua_State *L = lua_newstate(limited_alloc, lim);
  if (!L) {
    free(lim);
    return NULL;
  }
  const luaL_Reg safe[] = {
      {LUA_GNAME, luaopen_base},          {LUA_COLIBNAME, luaopen_coroutine},
      {LUA_TABLIBNAME, luaopen_table},    {LUA_STRLIBNAME, luaopen_string},
      {LUA_MATHLIBNAME, luaopen_math},    {LUA_UTF8LIBNAME, luaopen_utf8},
      {NULL, NULL}};
  for (const luaL_Reg *lib = safe; lib->func; lib++) {
    luaL_requiref(L, lib->name, lib->func, 1);
    lua_pop(L, 1);
  }
  /* Base functions that reach the file system. */
  const char *unsafe[] = {"dofile", "loadfile", NULL};
  for (const char **name = unsafe; *name; name++) {
    lua_pushnil(L);
    lua_setglobal(L, *name);
  }
  lua_pushcfunction(L, safe_setmetatable);
  lua_setglobal(L, "setmetatable");
  lua_pushcfunction(L, print_to_stderr);
  lua_setglobal(L, "print");
  return L;
}

/* Arms the instruction budget on one thread (each coroutine needs its own hook). */
DEN_API void den_set_budget(lua_State *L, long long instructions) {
  void *ud;
  lua_getallocf(L, &ud);
  ((DenLimits *)ud)->budget = instructions;
  lua_sethook(L, budget_hook, LUA_MASKCOUNT, HOOK_EVERY);
}

DEN_API size_t den_memory_used(lua_State *L) {
  void *ud;
  lua_getallocf(L, &ud);
  return ((DenLimits *)ud)->used;
}

DEN_API void den_close(lua_State *L) {
  void *ud;
  lua_getallocf(L, &ud);
  lua_close(L);
  free(ud);
}

/* Pushes one string; runs protected because the allocation can fail. */
static int push_string(lua_State *L) {
  const char *data = (const char *)lua_touserdata(L, 1);
  size_t len = (size_t)lua_tointeger(L, 2);
  lua_pushlstring(L, data, len);
  return 1;
}

/* Pushes a copy of data onto L. Returns a Lua status (LUA_OK on success). */
static int protected_push(lua_State *L, const char *data, size_t len) {
  if (!lua_checkstack(L, 4)) return LUA_ERRMEM;
  lua_pushcfunction(L, push_string);
  lua_pushlightuserdata(L, (void *)data);
  lua_pushinteger(L, (lua_Integer)len);
  int status = lua_pcall(L, 2, 1, 0);
  if (status != LUA_OK) lua_pop(L, 1);
  return status;
}

/* The registry key of the entry function is the address of this. */
static const char entry_key = 0;

static int run_prelude(lua_State *L) {
  const char *data = (const char *)lua_touserdata(L, 1);
  size_t len = (size_t)lua_tointeger(L, 2);
  if (luaL_loadbufferx(L, data, len, "=prelude", "t") != LUA_OK) return lua_error(L);
  lua_call(L, 0, 1);
  luaL_checktype(L, -1, LUA_TFUNCTION);
  lua_rawsetp(L, LUA_REGISTRYINDEX, &entry_key);
  return 0;
}

/* Runs the prelude on the main state and keeps the function it returns, the
 * entry of every task. On error the message stays on the stack. */
DEN_API int den_prelude(lua_State *L, const char *data, size_t len) {
  lua_pushcfunction(L, run_prelude);
  lua_pushlightuserdata(L, (void *)data);
  lua_pushinteger(L, (lua_Integer)len);
  return lua_pcall(L, 2, 0, 0);
}

/* Creates a thread with the entry function and the payload on its stack,
 * anchors it in the registry, and returns (thread, ref). */
static int new_task(lua_State *L) {
  const char *data = (const char *)lua_touserdata(L, 1);
  size_t len = (size_t)lua_tointeger(L, 2);
  lua_State *T = lua_newthread(L);
  lua_rawgetp(L, LUA_REGISTRYINDEX, &entry_key);
  lua_pushlstring(L, data, len);
  lua_xmove(L, T, 2);
  lua_pushvalue(L, -1);
  lua_pushinteger(L, luaL_ref(L, LUA_REGISTRYINDEX));
  return 2;
}

/* Starts a task: a coroutine that will call the entry function with one string.
 * Returns the thread (resume it with den_resume and nargs 1) or NULL. */
DEN_API lua_State *den_task(lua_State *L, const char *data, size_t len, int *ref) {
  if (!lua_checkstack(L, 4)) return NULL;
  lua_pushcfunction(L, new_task);
  lua_pushlightuserdata(L, (void *)data);
  lua_pushinteger(L, (lua_Integer)len);
  if (lua_pcall(L, 2, 2, 0) != LUA_OK) {
    lua_pop(L, 1);
    return NULL;
  }
  lua_State *T = lua_tothread(L, -2);
  *ref = (int)lua_tointeger(L, -1);
  lua_pop(L, 2);
  return T;
}

/* Resumes a task. With data != NULL it first passes data as the reply to the
 * last yield. The thread's budget is refilled on each resume. */
DEN_API int den_resume(lua_State *L, lua_State *T, const char *data, size_t len, long long budget, int *nresults) {
  int nargs = 1; /* first resume: the payload is already on T's stack */
  if (data) {
    int status = protected_push(L, data, len);
    if (status != LUA_OK) {
      lua_settop(T, 0); /* no stale value is read as the error message */
      return status;
    }
    lua_settop(T, 0);
    lua_xmove(L, T, 1);
  }
  den_set_budget(T, budget);
  return lua_resume(T, L, nargs, nresults);
}

/* Ends task T and drops its registry anchor, so the GC can free it. A task that
 * failed can have variables to close; lua_closethread calls their __close
 * protected and on what is left of the budget. With none left, nothing is
 * closed: no __close could run. */
DEN_API void den_release(lua_State *L, lua_State *T, int ref) {
  void *ud;
  lua_getallocf(L, &ud);
  if (((DenLimits *)ud)->budget > 0) lua_closethread(T, L);
  luaL_unref(L, LUA_REGISTRYINDEX, ref);
}

/* Whether each process that den starts gets a session of its own. Without one it shares the terminal of
 * den, and an interactive shell can take the keyboard: the system then stops den at its next read. */
static volatile int own_session = 0;

#ifndef _WIN32
/* Runs in the child between fork and exec, so only async-signal-safe calls are allowed. */
static void leave_terminal(void) {
  if (own_session) setsid();
}
#endif

/* Sets own_session and returns the old value. Windows has no such sessions, so there it does nothing. */
DEN_API int den_own_session(int on) {
  int old = own_session;
#ifndef _WIN32
  static int registered = 0;
  if (!registered) registered = pthread_atfork(NULL, NULL, leave_terminal) == 0;
#endif
  own_session = on;
  return old;
}
