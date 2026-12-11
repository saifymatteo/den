/* Sandbox helpers that must run in C: Lua errors use longjmp, which must not
 * cross Dart frames. Dart only calls these; Lua never calls back into Dart. */
#include <stdlib.h>

#include "lauxlib.h"
#include "lua.h"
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

static void budget_hook(lua_State *L, lua_Debug *ar) {
  (void)ar;
  void *ud;
  lua_getallocf(L, &ud);
  DenLimits *lim = (DenLimits *)ud;
  lim->budget -= HOOK_EVERY;
  if (lim->budget <= 0) luaL_error(L, "instruction budget exceeded");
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
