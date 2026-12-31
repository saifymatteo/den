# 0030: den ships its guides, and tells the agent where they are

Status: accepted (2026-12-31)

## Context

den is made to be changed by its user, and the user has an agent at hand. But the agent knew nothing of den: the models learned no `den.*` function, the guide for authors was only on GitHub, and no text named it. Asked for an extension, an agent had to guess or to search.

pi solves this with a part of its system prompt: the paths of its installed docs, and when to read them.

## Decision

- `docs/` has a guide for each way to change den. `docs/README.md` leads to the smallest one that fits. The same pages serve the user and the agent.
- `tool/package.sh` puts the guides, their examples and `schemas/` into the package, so they fit the installed version and need no network.
- The bundled extension `context` adds a short part to the system prompt: the path of the guides, when to read them, and that the user has to type `/reload`. The core does not change.
- `context` finds the guides beside the running den. Without them, as with `dart run`, it adds nothing. `DEN_DOCS_DIR` names another directory, for a checkout and for tests.

## Why

- Files work with the tools that the agent has: it can search them, and read a part of a long one.
- The path is the same in each session and after an update, so the prompt cache holds ([ADR 0024](0024-stable-system-prompt.md)).
- The part costs about 200 tokens in each session (an estimate: 4 characters for a token). It says to read the guides only for a question about den, so other sessions pay no more than that.

## Rejected options

- **A bundled skill.** The list of skills has a description for each, so it costs about the same. `skills` reads only directories of the user and the project, and an option turns skills off.
- **The guides inside the binary, with a command `den docs`.** `bash` cuts long output, and the guide for authors is longer than that. The changelog is in the binary because den itself shows it.
- **Links to GitHub.** The branch `main` can describe functions that the installed den does not have.
- **A function `den.docs()`.** Only one extension needs the path, and `den.executable()` leads to it.

## Consequences

- A guide links only to other files of the package, or to a full address. `test/docs_test.dart` checks that, and the examples.
- With the option `confine_files`, the tool `read` does not reach the guides. The agent can use `bash`, which is not confined.
- An installer does not delete files, so a guide with a new name leaves the old one in the installed directory. `docs/README.md` no longer links to it.
