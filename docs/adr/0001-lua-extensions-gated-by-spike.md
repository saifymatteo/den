# 0001: Lua extensions, gated by a spike

Status: accepted (2026-12-11, milestone 0 passed: [issue #1](https://github.com/saifymatteo/den/issues/1))

## Context

The den core is AOT-compiled Dart. A compiled Dart binary cannot load Dart code at runtime ([dart-lang/sdk#50406](https://github.com/dart-lang/sdk/issues/50406)). Extensions must therefore run in another process, or in an embedded interpreter.

Lua is the common language for modding, and maki and Neovim use it. Process extensions are safer: a crash or hang stays in the extension. Lua through FFI is easier to write and faster, but a bug in the native binding can crash the whole harness.

## Decision

- Lua 5.4 through FFI is the main extension language.
- A process transport (JSON-RPC over stdio) is the second transport, for code in other languages.
- Both transports expose the same API.
- Lua is adopted only if the milestone 0 spike passes all five checks in `DESIGN.md` on Linux, macOS and Windows.

## Consequences

- If the spike fails, den uses the process transport only, and this ADR is superseded.
- den must bundle a native Lua library for each platform.

## Spike result

All five checks passed on Linux x64, macOS arm64 and Windows x64 (GitHub Actions). One Dart-to-Lua call costs 69-111 ns.

Patterns the core must keep from the spike (tag `spike/lua-ffi-m0`):

- `dart build cli` with a build hook compiles the vendored Lua source per platform (`native_toolchain_c`). No system Lua.
- A C shim owns the sandbox: a capped allocator, an instruction-count hook, and only the safe standard libraries.
- Host functions yield a request from a Lua coroutine; Dart serves it and resumes. A Lua error never unwinds through a Dart frame.
