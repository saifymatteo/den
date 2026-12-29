# 0018: den has one built-in look of its own

Status: accepted (2026-12-29). Replaces [ADR 0004](0004-rich-look-as-extensions.md).

## Context

ADR 0004 gave den two looks: a plain default, and the extension `den-look`, which copied Matteo's pi. Only `den-look` was in daily use, so each change of the look had to fit both. The sidebar of [ADR 0017](0017-widgets.md) also showed facts that the header, the rule above the input and the footer showed too.

A prototype compared three layouts in the real TUI (branch `prototype/look`): the sidebar holds all facts, one quiet column, and a card for each turn. Matteo chose the sidebar.

## Decision

- The TUI draws one look, with colors of its own. The extension `den-look` is gone.
- **Sidebar**, from 120 columns: the session, its place and its model at the top, then the widgets, then the status items. The header and the footer do not show next to it. It has no background, because a terminal can have a color or a picture of its own.
- **Narrow screen**, or with the sidebar hidden: one last line has the same facts in short.
- **The input** goes over the whole width, also under the sidebar, and has no sides. A selection of the terminal there gets only the text of the user.
- **Bands** tell who a part of the transcript is from. A band is tinted and has a bar at its left. A prompt of the user, a message of an extension to the model (a skill, the end of a job, the report of a subagent) and a group of tool calls each have colors of their own. The bar of a tool group tells whether a call runs or failed. What the model says has no band.
- A message of an extension stands right under the prompt that it belongs to.
- **Code blocks** have a line above with the language and the copy button. They have no sides, for the same reason as the input.
- **Tables** are a grid, because without lines they do not read as a table. Long cells wrap. The copy buttons stand in the top border.
- **Copy buttons** have one look: `── copy text ──`, a piece of line with words in it, at the top right of what they copy. The label names what it copies, because a part can hold another one, such as a list with a code block. In a code block it is part of the line above, and in a table part of the top border; there it always shows. Each other block of a reply, each prompt, message of an extension, tool group and call shows it under the mouse, in the blank row above the text. Such parts are those of Matteo's `pi-cell-actions`. The clicked button shows a `✓`.
- **A thumb** at the right edge of the transcript shows how much there is. It has no track, because the line of the sidebar stands next to it.
- `den.ui.style` stays, to change parts of the look: `prompt`, `code.color`, `reply` and `tool`.
- `den.ui.style` loses `bar`, `footer`, `code.border`, `code.label` and `tool.border`, and `den.ui.status` loses the position `bar`, because their places are gone.

## Why

- One look means that each change is made and tested once.
- The sidebar shows each fact once, and the transcript gets the rows of the header and the footer.
- Three kinds of buttons (a line, a row below, filled boxes) made each part of a reply look like another program. The line of the code block fits all.
- Each part has a blank row above, so buttons there cover no text, and the user needs no first step such as a `⋯` to open them.
- One button for the last reply of a turn is not enough: the useful part is often one block, or an earlier message.

## Considered options

- **Keep `den-look` and change it.** The layout itself changes, and an extension cannot change the layout.
- **A card for each turn.** It folds old turns, but its frame takes two columns and gets into each selection of the terminal.
- **`den.ui.message` for messages of extensions.** `den.prompt` and the `prompt` handlers already name the extension and the title. A new function would add nothing yet.

## Consequences

- An extension that uses a removed section or position gets an error.
- `--disable den-look` is an error, because no such extension exists. The name in `settings.json` does no harm.
- A selection of the terminal over the transcript still includes the sidebar. A drag inside den does not, and Ctrl+P hides the sidebar.
- The keys and the reading of pi's configuration files do not change.
