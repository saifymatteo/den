# 0021: Extension modules and collections

Status: accepted (2026-12-30). Changes two points of [ADR 0008](0008-extension-settings-and-installs.md): an extension is no longer one Lua file, and one repository can hold several extensions.

## Context

den loads only the `init.lua` of an extension, and Lua in den has no `require`. So the bundled extensions copy code: three of them read server-sent events, five look up pi's agent directory, and the copies differ in small ways. [ADR 0003](0003-claude-code-relay.md) left modules to a later ADR.

An author with many extensions has the same problem, and cannot publish them from one repository. pi solves both with npm packages.

## Decision

- `require("name")` loads a module from the directory of the extension. `require("den.name")` loads a **den module**, which den ships. The prefix `den.` is reserved.
- Every extension may use the den modules, also a third-party one. den ships a module only when at least two extensions that den maintains need it, bundled or in `den-extensions` ([ADR 0022](0022-den-extensions-repository.md)). The first ones: `den.sse`, `den.paths`, `den.frontmatter`, `den.text` and `den.mask`.
- den reads the Lua files of an extension at its load and at `/reload`, not at `require`. So `require` needs no capability, and an edit counts from the next `/reload`.
- A module runs in the Lua state of the extension that loads it, with the capabilities of that extension. Two extensions never share the state of a module.
- A **collection** is one repository or directory with several extensions, and modules that they share. The user installs all of its extensions or only some, approves the capabilities of each, and turns each on or off.
- `collection.json` at the root of a collection names the directories of its extensions. Shared modules are in `lib/` beside it. `require("name")` looks in the directory of the extension first, then in that `lib/`. A repository with one extension stays as it is and needs no `collection.json`.
- `den install <source>` shows the capabilities of each extension of the collection and installs all after one yes. `den install <source> <name>...` installs only those. An update that brings a new extension names it and does not install it.
- `--extension <dir>` also works on one extension inside a collection: den finds the `collection.json` of its parent, so the shared modules load during development.
- An extension cannot load a module of another extension, or of another collection.
- A `den.*` function or a den module that has to go is deprecated first: it still works, gives a notice, and `CHANGELOG.md` names it and its replacement. A later release removes it. den promises no fixed time.

## Why

- `require` is what Lua authors and their editors know.
- The extensions of a collection come from the same commit, so sharing needs no versions, no load order and no rule for a missing part.

## Considered options

- **A package manager, as pi has with npm.** Versions of libraries that depend on each other are the hard part, and no den extension needs them.
- **Modules of any other installed extension.** What happens when that one is off, older or gone? The author copies the file instead.
- **Copy shared code with a script of the author.** It works without a change of den, but each repository would still hold one extension.

## Consequences

- A change of a den module can break extensions that den cannot see. This is why the list stays short.
- An extension that needs a newer den fails to load with an error that names the missing module.
- The installed extensions of a git collection share one checkout, so they move together or not at all. A no to the new access of one, or an installed extension that left the collection, keeps all of them at the old commit. The user can remove that one, and then update the others.
- To install one more extension of a collection takes the newest commit, so it updates the installed ones too. den says so before the question.
