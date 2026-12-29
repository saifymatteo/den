# 0017: Extensions send widgets as rows, and the TUI places them

Status: accepted (2026-12-29, widget grilling). Adds the side panels that [ADR 0004](0004-rich-look-as-extensions.md) left for later.

## Context

Matteo's pi has a sidebar from `pi-atelier`: changed files, context, usage, subagents. den has only status items of one line. Other users must be able to add widgets of their own, and widgets must work on a wide and on a narrow screen.

A prototype compared three layouts in the real TUI with fake data (branch `prototype/widgets`): a sidebar, a band at the top, and a row above the input that opens a panel.

## Decision

### The API

- `den.ui.widget(id, {title, count, summary, color, rows, replaces})` shows a widget. A later call with the same id replaces it, and `nil` removes it. It needs no capability, as `den.ui.status`.
- A widget with no rows does not show, but `/widgets` lists it. So the user can hide or move a widget such as Jobs before a job runs.
- A row has a `label` with an optional `mark`, `color` and `values`, or it is a progress `bar`. With `cut = "start"`, a long path keeps its file name. With `since`, the TUI shows the time that passed and counts it itself.
- The extension never learns the width. The TUI cuts, aligns and scrolls.
- The core checks the data, removes control characters and forwards it in the client protocol. A widget belongs to its extension: two extensions can use the same id.
- `den.on("meter", fn)` is a new event with the context meter.
- Version 1 has no actions on rows. A click on a title folds the widget.

### The layout

- From 120 columns: a **sidebar** of 40 columns on the right, so the transcript keeps 80.
- Below 120 columns: a **summary row** above the input with the summary of each widget. It opens a panel at the same place.
- Ctrl+P (`app.widgets.toggle`) shows or hides the sidebar, or opens or closes the panel.
- With no widget, neither the sidebar nor the summary row shows.

### The user decides

- `/widgets` sets the order and the visibility, for all projects, in `settings.json`. A new widget shows until the user hides it.
- `replaces` names the footer item that shows the same data. The TUI hides that item while the widget is visible, and shows it again when the user hides the widget.

### The first widgets

| Widget | Extension |
|---|---|
| Changed files | `changes` (new) |
| Context | `meter` (new) |
| Claude usage | `claude-code` |
| Subagents | `agents` |
| Jobs | `bash` |

- `changes` shows all uncommitted changes of the git working tree. It runs git at the session start, after each tool call and at the end of a turn.
- `changes` and `meter` are on by default. The context widget is always there, so the sidebar does not come and go with each job.

## Why

- Rows need no Lua call for a resize, all widgets look alike, and a later GUI can draw them too.
- The sidebar costs no height. On a narrow screen, one row costs the least, and a panel above the input is near the eyes and the keys.
- Each extension has its own Lua state, so one widget cannot collect data from two extensions. Small widgets fit that.

## Considered options

- **The extension draws lines for a given width**, as in pi. It allows any drawing, but each resize would call into Lua, and each extension would solve narrow screens again.
- **A band at the top.** It takes seven rows from the transcript and has room for four widgets at most.
- **A summary row at the top on a narrow screen.** We agreed on it first. The prototype showed that the row above the input is better.
- **A todo widget.** The agent would have to keep the list up to date. An extension can add one.

## Consequences

- The default look is no longer one column on a wide screen. With no extensions loaded, it still is.
- An edit in another editor shows only after the next tool call or turn.
- A chart or another free drawing is not possible until rows get a new kind.
- The width of the sidebar is fixed.
