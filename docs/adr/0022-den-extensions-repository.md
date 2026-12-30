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
