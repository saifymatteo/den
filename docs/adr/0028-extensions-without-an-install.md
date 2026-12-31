# 0028: Extensions that load without an install

Status: accepted (2026-12-31). Changes [ADR 0008](0008-extension-settings-and-installs.md): the settings no longer keep the approved capabilities, and a directory that the user chose needs no approval. Changes [ADR 0021](0021-extension-modules-and-collections.md): an update can add a new extension of a collection.

## Context

pi loads each extension in `~/.pi/agent/extensions`, and those that its settings name by path. In den, an own extension needed `den install`. That wrote an object into `settings.json`, by the name of the extension, with an absolute path and a list of capabilities. So the file did not fit another machine, and a user who edits it by hand would think that the list is theirs to fill in.

## Decision

- den loads each directory in `<data dir>/extensions` that has an `extension.json`, or all extensions of one with a `collection.json`. A link to a directory counts too.
- `extensions` in `settings.json` is a list of texts that the user can write by hand, as in pi:
  - a directory: an absolute path, or one that starts with `~/`. `den install <directory>` writes `~/` for the home directory.
  - a git source: `<repository>`, with an optional `@<ref>` and then an optional `:<directory>`, such as `git:github.com/saifymatteo/den-extensions:web`. A ref of git has no `:`, so the form is clear.
- A git source without a directory is the whole repository, so all extensions of a collection. An update asks before it adds a new one. `den remove <name>` of one of them writes an item for each of the others.
- The name of an extension is only in its `extension.json`. When two items give the same name, the first one loads, and the other one gives a warning.
- Who puts a directory there, or names it in the settings, approves it. den does not ask, also when it wants more access later.
- A git source still needs `den install` or `den update` to fetch its files, and both ask. An update asks when the new commit wants more than the installed one. The installed commit is the record of what the user approved, so `settings.json` keeps no list. An old list in the file is ignored, and goes with the next change.
- An item of the settings wins over a directory of the same name in `<data dir>/extensions`. Both replace a bundled extension, and `--extension` replaces all.
- `/extensions` and `--disable` turn such an extension off, as any other.

## Not loaded

- **Extensions of a project**, such as `.den/extensions` in a repository, and a source with a relative path: a cloned repository could then run code. pi asks whether the user trusts the project. den has no such question.
- **Checkouts that den made in `<data dir>/extensions`** and that no item uses any more. This happens when machines share the settings and one of them removes an extension. den knows its checkouts: they are at a commit, not on a branch, and name no remote.

## Considered options

- **An object for each extension, by name.** The user has to repeat the name, and a whole collection needs an entry for each extension.
- **A list for paths and one for git**, `extensions` and `packages` in pi. The start of the text tells them apart.
- **Follow a named extension that moves to another directory.** The item names the directory, so den says that it is gone.
- **Keep the approved list in a file of den.** The installed commit says the same.

## Consequences

- What can write into `<data dir>/extensions` can add code that runs at the next start. Before, it had to change `settings.json` too, which is no harder.
- On another machine with the same settings, the first `den update` asks for the access of each extension from git. A script needs `--yes`.
- den reads the old objects, and writes the list at the next change. An older den does not start with the list. `den update` works there, because it does not read the settings.
- Without its files, as on a new machine, an extension has the name of its directory or repository in messages.
