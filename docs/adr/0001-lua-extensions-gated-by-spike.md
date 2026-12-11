# 0001: Lua extensions, gated by a spike

Status: proposed (waits for milestone 0)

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
