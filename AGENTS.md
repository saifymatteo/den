# AGENTS.md

den is a minimal agent harness in Dart. Read `DESIGN.md` before any change: it holds every settled decision and the milestone order. A change that contradicts it needs a new ADR in `docs/adr/` first.

Core rule: the core stays a room. A feature that one extension can supply (a tool, a provider, a UI point) belongs in an extension, not in the core.

Platforms: Linux and macOS are first class. Windows must keep working. Code that touches paths, processes or native libraries handles all three.

## Layout

- `bin/den.dart`: entry point. `lib/src/cli.dart` parses flags and runs a client (headless `-p` today).
- `lib/src/core/`: the core. `core.dart` (agent loop, client protocol, host functions, capabilities), `extensions.dart` (manifests, registry), `event_log.dart` (append-only JSONL), `history.dart` (derived history, pure).
- `lib/src/lua/`: the Lua host. `ffi.dart` (bindings), `host.dart` (one Lua state per extension, coroutine tasks), `prelude.lua` (the `den` API and JSON, runs before each extension).
- `native/den_shim.c` + `hook/build.dart`: the C shim and the build hook that compiles it with `vendor/lua-5.4.9` (ADR 0001). Data crosses Dart and Lua only as JSON strings.
- `extensions/<name>/`: bundled extensions, `extension.json` (name, capabilities) + `init.lua`.
- `lib/src/bundled.g.dart`: generated; embeds the prelude and `extensions/`. After you change a `.lua` or `extension.json` file, run `dart run tool/bundle.dart`.
- `test/`: tests drive den from outside through `test/support/harness.dart` (temp data and work dirs, the scripted `echo` provider via `DEN_ECHO_SCRIPT`). Assert on client protocol messages, CLI output and the event log.

## Commands

- Test: `dart test` (CI also runs `dart format --set-exit-if-changed .` and `dart analyze --fatal-infos`).
- Test on macOS: `bash tool/mac-test.sh` runs `dart test` over SSH on `$DEN_MAC_HOST` (default `mac`); CI has no macOS while the repo is private.
- Build: `dart build cli -t bin/den.dart`; the binary is in `build/cli/<os>_<arch>/bundle/bin/`.
- Try: `DEN_ECHO_SCRIPT=script.json den --provider echo -p "hi"`, where `script.json` is `[{"text": "Hello."}]`.

Commits: conventional commits (`feat: …`, `fix: …`, `chore: …`).

## Agent skills

### Issue tracker

Issues live in GitHub Issues of `saifymatteo/den`. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
