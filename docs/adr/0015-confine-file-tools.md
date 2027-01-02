# 0015: An option keeps the file tools in the working directory

Status: accepted (2026-12-29)

## Context

`read`, `write` and `edit` have the capability `fs`: they reach every file of the user. Issue #16 decided that a limit is opt-in. The core has the check already: an extension with `fs:cwd` gets an error for a path outside the working directory, symlinks resolved.

## Decision

- The core has an option `confine_files`, off by default. `/settings` shows it, and a change counts at once.
- An extension that takes its paths from the model says `"confinable": true` in `extension.json`. While the option is on, its `fs` acts as `fs:cwd`. The bundled ones are `read`, `write` and `edit`.
- **`bash` is not confined.** The model can still read and write any file with a command. The option guards against mistakes, such as a wrong absolute path. It is no sandbox. Its description in `/settings` says so.

## Why

- The manifest marks the extension, so the core names none, and a third-party file tool can take part.
- Other extensions with `fs` have files of their own, such as `~/.den/providers.json`. A limit for all would break them.

## Considered options

- **`fs:cwd` in the manifests of the three tools.** It would count for every user, and #16 decided against that.
- **A second set of tools in an extension of its own.** It would repeat the code of three tools to change one word.
- **A real sandbox of the system, `bash` included.** Linux, macOS and Windows each need another one. That is a project of its own.

## Consequences

- With the option on, `read` cannot open a skill outside the working directory, such as one in `~/.agents/skills`. `/skill:<name>` still adds its `SKILL.md`, because the `skills` extension reads that itself, but not the files that it refers to. The same holds for images that the `clipboard` extension puts into the temp directory.
- The model sees the error `is outside the working directory`, and can turn to `bash`.
- A subagent reads the same settings, so it is confined to its own working directory.
