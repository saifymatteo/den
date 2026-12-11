import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

/// Compiles vendored Lua 5.4 plus the den C shim into one shared library.
void main(List<String> args) async {
  await build(args, (input, output) async {
    final luaSrc = input.packageRoot.resolve('vendor/lua-5.4.9/src/');
    final excluded = {'lua.c', 'luac.c'}; // standalone interpreter and compiler
    final luaFiles = Directory.fromUri(luaSrc)
        .listSync()
        .map((e) => e.uri.pathSegments.last)
        .where((name) => name.endsWith('.c') && !excluded.contains(name))
        .map((name) => 'vendor/lua-5.4.9/src/$name');

    final os = input.config.code.targetOS;
    await CBuilder.library(
      name: 'den_lua',
      assetName: 'src/lua.dart',
      sources: [...luaFiles, 'native/den_shim.c'],
      includes: ['vendor/lua-5.4.9/src'],
      defines: {
        if (os == OS.windows) 'LUA_BUILD_AS_DLL': null else 'LUA_USE_POSIX': null,
      },
      libraries: [if (os == OS.linux) 'm'],
    ).run(input: input, output: output);
  });
}
