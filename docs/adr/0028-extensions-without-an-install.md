# 0028: Extensions that load without an install

Status: accepted (2026-12-31). Changes [ADR 0008](0008-extension-settings-and-installs.md): the settings no longer keep the approved capabilities, and a directory that the user chose needs no approval.

## Context

pi loads each extension in `~/.pi/agent/extensions`, and those that its settings name by path. In den, an own extension needed `den install`. That wrote an absolute path and a list of capabilities into `settings.json`. So the file did not fit another machine, and a user who edits it by hand would think that the list is theirs to fill in.

## Decision

- den loads each directory in `<data dir>/extensions` that has an `extension.json`, or all extensions of one with a `collection.json`. A link to a directory counts too.
- `extensions.<name>.source` in `settings.json` can be written by hand. It is a git source, an absolute path, or a path that starts with `~/`. `den install <directory>` writes `~/` for the home directory.
- Who puts a directory there, or names it in the settings, approves it. den does not ask, also when it wants more access later.
- A git source still needs `den install` or `den update` to fetch its files, and both ask. An update asks when the new commit wants more than the installed one. The installed commit is the record of what the user approved, so `settings.json` keeps no list. An old list in the file is ignored, and goes with the next change.
- An entry in the settings wins over a directory of the same name in `<data dir>/extensions`. Both replace a bundled extension, and `--extension` replaces all.
- `/extensions` and `--disable` turn such an extension off, as any other.

## Not loaded

- **Extensions of a project**, such as `.den/extensions` in a repository, and a source with a relative path: a cloned repository could then run code. pi asks whether the user trusts the project. den has no such question.
- **Checkouts that den made in `<data dir>/extensions`** and that no entry uses any more. This happens when machines share the settings and one of them removes an extension. den knows its checkouts: they are at a commit, not on a branch, and name no remote.

## Considered options

- **A new setting with a list of paths**, as `extensions` in pi. `source` takes a directory already, and two places for the same thing need a rule for which one wins.
- **Keep the approved list in a file of den.** The installed commit says the same.

## Consequences

- What can write into `<data dir>/extensions` can add code that runs at the next start. Before, it had to change `settings.json` too, which is no harder.
- On another machine with the same settings, the first `den update` asks for the access of each extension from git. A script needs `--yes`.
- An older den that reads the new `settings.json` finds no approved list. It does not load an extension that needs access until `den update` ran there.
