# 0022: Most extensions live in a repository of their own

Status: accepted (2026-12-30). Builds on [ADR 0021](0021-extension-modules-and-collections.md). Changes which extensions den bundles (DESIGN.md, "Bundled extensions").

## Context

The binary holds 20 extensions, about 6,250 lines of Lua. Several serve one service or one terminal, and most people never turn them on. Each fix of one needs a release of den. No collection exists yet that shows other authors how to make one.

## Decision

- den bundles what a new den needs to work without the network: `bash`, `read`, `edit`, `write`, `claude-code`, `http-providers`, `context`, `skills`, `mcp` and `clipboard`. The hidden `echo` stays too, because the tests of den and of extensions need a provider that plays a script.
- These move to the collection `saifymatteo/den-extensions`: `agents`, `agent-messages`, `changes`, `herdr`, `hindsight`, `meter`, `redact`, `session-rename` and `web`.
- After the update, den names each moved extension that was on, with the command that installs it. It installs nothing itself. Options and secrets stay, because they are stored by the name of the extension.
- The bundled extensions are a collection too. The code that `claude-code` and `http-providers` share for the format of Claude is in its private `lib/`, not in a den module.

## Why

- An extension can get a fix without a release of den.
- den uses collections itself, so a gap in them shows early.
- The format of Claude changes often. A private module can change without a deprecation.

## Consequences

- A new den does not mask secrets in tool output until the user installs `redact`. The README says so.
- A new den has no widgets. The context use still shows as a status item.
- An extension of the collection can need a newer den than the user has. It then fails to load with an error that names what is missing.
- Tests that need a fake server or a fake program move along in Dart, and use den as a dependency. The others use `den test`.

## The notice (added with the move)

- It shows at each start until the user installs the extension or turns it off in `/extensions`. A notice that shows only once is easy to miss, and without `redact` secrets are not masked.
- `den -p` prints it as one line on stderr. It stays quiet about release notes (ADR 0020), but this is a loss of protection: who uses only `den -p` must learn that `redact` is gone. The answer on stdout stays the same.
- "On by default" is not in the settings, so den takes the sessions of an older den as the sign. v0.3.0 had only `redact` on by default. `changes`, `meter` and `agent-messages` were in no release, so den names them only when `changelog.json` shows a later build.
- den saves the names in `enabled` of `settings.json`. The core knows the list of names, the source of the collection, and the short problem text that it lists with each name in `/extensions` (`lib/src/core/extensions.dart`). The notice at the start belongs to the clients (`lib/src/moved.dart`).
- `--disable` still takes the moved names, installed or not.
- `"default": false` in `extension.json` is gone: every bundled extension is on until the user turns it off.
