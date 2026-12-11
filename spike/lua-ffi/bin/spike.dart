// Milestone 0 spike: runs the five checks from issue #1 and prints PASS/FAIL.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:lua_ffi_spike/src/lua.dart';

const memoryLimit = 64 * 1024 * 1024;
const bigBudget = 1 << 40;

// Host functions are plain Lua that yield a request; Dart serves it and resumes.
// No Lua error ever unwinds through a Dart frame.
const prelude = '''
den = {}
function den.proc(cmd, ...) return coroutine.yield("proc", cmd, ...) end
function add(a, b) return a + b end
''';

var failures = 0;

void report(String check, bool ok, String detail) {
  if (!ok) failures++;
  print('${ok ? 'PASS' : 'FAIL'}  $check: $detail');
}

L newState() {
  final s = den_newstate(memoryLimit);
  if (s == nullptr) throw StateError('den_newstate failed');
  den_set_budget(s, bigBudget);
  final err = luaLoad(s, prelude);
  if (err != null || luaPcall(s, 0, 0) != luaOk) throw StateError('prelude: $err');
  return s;
}

/// Runs [source] as a fresh coroutine and serves its host requests.
/// Returns (status, first result or error message).
Future<(int, String?)> runTask(L s, String source, {int budget = bigBudget}) async {
  final thread = lua_newthread(s);
  final err = luaLoad(thread, source);
  if (err != null) {
    luaPop(s, 1);
    return (luaErrSyntax, err);
  }
  den_set_budget(thread, budget);
  final nres = calloc<Int>();
  try {
    var nargs = 0;
    while (true) {
      final status = lua_resume(thread, s, nargs, nres);
      if (status == luaYield) {
        nargs = await serve(thread, nres.value);
        continue;
      }
      final value = lua_gettop(thread) > 0 ? luaToString(thread, -1) : null;
      return (status, value);
    }
  } finally {
    calloc.free(nres);
    luaPop(s, 1); // drop the thread; the GC reclaims it
  }
}

/// Reads a yielded request, runs it in Dart, pushes the reply. Returns reply count.
Future<int> serve(L thread, int count) async {
  final values = [for (var i = 1; i <= count; i++) luaToString(thread, -count + i - 1)];
  lua_settop(thread, 0);
  if (values.first == 'proc') {
    final result = await Process.run(values[1]!, values.sublist(2).cast<String>(), runInShell: Platform.isWindows);
    lua_pushinteger(thread, result.exitCode);
    luaPushString(thread, result.stdout as String);
    return 2;
  }
  luaPushString(thread, 'unknown host request: ${values.first}');
  return 1;
}

Future<void> main() async {
  final s = newState();
  print('Lua spike on ${Platform.operatingSystem} ${Platform.version.split(' ').first}');

  // 1. Loading works if we got here and a call returns.
  final (st1, v1) = await runTask(s, 'return _VERSION');
  report('1 load', st1 == luaOk && v1 == 'Lua 5.4', 'version=$v1');

  // 2. Errors are reported and the state stays usable.
  final (stSyntax, eSyntax) = await runTask(s, 'return (');
  final (stRun, eRun) = await runTask(s, 'error("boom")');
  final (stNil, eNil) = await runTask(s, 'local t = nil; return t.x');
  final (stIo, eIo) = await runTask(s, 'return io.open("/etc/passwd")');
  final (stAfter, vAfter) = await runTask(s, 'return add(2, 3)');
  report(
    '2 errors',
    stSyntax == luaErrSyntax && stRun == luaErrRun && stNil == luaErrRun && stIo == luaErrRun && vAfter == '5',
    'syntax="$eSyntax" | runtime="$eRun" | nil="$eNil" | sandbox="$eIo" | after=$vAfter',
  );

  // 3. Endless loop and memory bomb are stopped.
  final loop = Stopwatch()..start();
  final (stLoop, eLoop) = await runTask(s, 'while true do end', budget: 100000000);
  loop.stop();
  final (stMem, eMem) = await runTask(s, 'local t = {} for i = 1, 1e9 do t[i] = string.rep("x", 1000) .. i end');
  final (stOk, vOk) = await runTask(s, 'return add(40, 2)');
  report(
    '3 limits',
    stLoop == luaErrRun && stMem == luaErrMem && vOk == '42',
    'loop="$eLoop" in ${loop.elapsedMilliseconds}ms | mem status=$stMem "$eMem" '
        '| used after GC=${den_memory_used(s) ~/ 1024}KiB | after=$vOk',
  );

  // 4. Async host call: Lua asks Dart to run a process, two tasks interleave.
  final cmd = Platform.isWindows ? 'cmd' : 'echo';
  final args = Platform.isWindows ? '"/c", "echo hi"' : '"hi"';
  final results = await Future.wait([
    runTask(s, 'local code, out = den.proc("$cmd", $args) return code .. ":" .. out'),
    runTask(s, 'local a = select(2, den.proc("$cmd", $args)) local b = select(2, den.proc("$cmd", $args)) return a .. b'),
  ]);
  report(
    '4 async host',
    results.every((r) => r.$1 == luaOk) && results[0].$2!.trim() == '0:hi',
    'task1=${results[0].$2?.trim()} | task2=${results[1].$2?.replaceAll(RegExp(r'\s+'), ' ').trim()}',
  );

  // 5. Dart -> Lua call cost: median over 10 batches of 100k calls to add(a, b).
  final name = 'add'.toNativeUtf8();
  final perCallNs = <double>[];
  for (var batch = 0; batch < 10; batch++) {
    final sw = Stopwatch()..start();
    for (var i = 0; i < 100000; i++) {
      lua_getglobal(s, name.cast());
      lua_pushinteger(s, i);
      lua_pushinteger(s, 1);
      luaPcall(s, 2, 1);
      lua_tointegerx(s, -1, nullptr);
      luaPop(s, 1);
    }
    perCallNs.add(sw.elapsedMicroseconds * 1000 / 100000);
  }
  malloc.free(name);
  perCallNs.sort();
  final median = perCallNs[perCallNs.length ~/ 2];
  report('5 call cost', median < 10000, 'median ${median.toStringAsFixed(0)} ns per call');

  print('memory in use at end: ${den_memory_used(s) ~/ 1024} KiB');
  den_close(s);
  print(failures == 0 ? 'ALL PASS' : '$failures FAILED');
  exit(failures == 0 ? 0 : 1);
}
