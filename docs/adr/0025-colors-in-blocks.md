# 0025: Messages of extensions render as Markdown, and `read` shows files in color

Status: accepted (2026-12-30). Changes one point of [DESIGN.md](../../DESIGN.md): tool output is no longer always plain text. Adds to [ADR 0019](0019-themes.md).

## Context

An open skill, report or file was text in one color. Matteo could not read it easily.

## Decision

- A message of an extension with a heading, a list, a quote, a code block or a table renders as Markdown. A line that is only a tag, such as `<skill name="...">`, stays as a dim line of its own.
- Other text of an extension, such as the end of a job, keeps each sign, space and line. Only the colors change.
- A file that `read` shows has the colors of its language, by its name. Markdown too: its signs stay, because the user compares it with the file.
- The output of other tools stays plain, and an error stays red. The copy buttons give the raw text.
- The colors are those of the theme. On a band, den makes a color lighter or darker until its contrast is 4.5.
- The package `val_highlight` finds the parts of a file.

## Why

- A job message can hold a command such as `rm **/a_*`. Markdown would take signs out of it.
- `val_highlight` is pure Dart without dependencies, under the BSD licence, which fits AGPL-3.0. It knows 55 languages, Lua and Markdown among them, and its time grows in step with the text.

## Considered options

- **`opal`.** It has no Lua and calls itself experimental.
- **`highlight`.** Its last release is from 2021.
- **Our own rules for Markdown only.** No dependency, but no colors for code.

## Consequences

- `read` from the middle of a file can color its first lines wrongly, for example inside a long comment.
- `edit` reports one line and no diff, so it has no colors for added and removed lines. A `.diff` or `.patch` file has them.
