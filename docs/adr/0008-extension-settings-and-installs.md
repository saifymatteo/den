# 0008: Extension settings and third-party extensions

Status: accepted (2026-12-28). [ADR 0028](0028-extensions-without-an-install.md) changes where the approval is kept, and what needs one.

## Context

den could turn off a bundled extension only with `--disable`, and load another one only with `--extension`, both for one run. pi keeps such choices in `settings.json` and has `pi install`, `pi update` and `pi config`.

## Decision

- `<data dir>/settings.json` holds `disabled` and `enabled` (names, only choices against the default) and `extensions` (name to `source` and approved `capabilities`). It counts for every project. `/extensions` in the TUI changes `disabled`; the commands below change the rest.
- `den install <source>`, `den remove <name>` and `den list` manage third-party extensions. A source is a directory, which loads in place, or a git repository with an optional `@<branch, tag or commit>`. The root of the source holds `extension.json` and `init.lua`.
- `den update` updates den itself, `den update --extensions` the extensions, `den update <name>` one of them, and `den update --all` everything, as in pi.
- den asks before it gives an extension its capabilities. It saves the answer. An extension that later declares more does not load until `den update <name>` got a new yes. `--yes` agrees without a question. When there is a question but no terminal and no `--yes`, den leaves that extension as it is. An update that wants no more access asks nothing, so a script can run it.
- The start of den never uses the network. An installed extension whose files are missing gives a warning.

## Why

- Capabilities are declared by the extension itself. For a bundled one that is enough; for code of a stranger, only the user can grant them.
- The commands are in the CLI, not in an extension: they must work when an extension is broken, and no extension should install others.

## Considered options

- **npm sources, as in pi.** An extension is one Lua file, so npm would add a dependency on Node for nothing.
- **Settings per project.** They need pi's project trust, because a cloned repository could then turn extensions on. This can come later.
- **Updating extensions with a plain `den update`.** New code of strangers should not arrive as a side effect of an update of den.

## Consequences

- Capabilities limit the host functions only. Every extension sees the prompts, tool calls and results of the session, and `den install` says so.
- One repository holds one extension.
- A source that is a directory has a different path on each machine, so sharing `settings.json` works best with git sources.
