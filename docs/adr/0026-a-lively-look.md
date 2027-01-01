# 0026: A sidebar of full height, one list of items, and motion

Status: accepted (2026-12-30). [ADR 0032](0032-words-above-the-input.md) changed what the rule above the input says during a turn. Replaces the layout of [ADR 0017](0017-widgets.md), and the place of the input, the sidebar and the narrow screen in [ADR 0018](0018-a-look-of-its-own.md).

## Context

Two plugins for Claude Code, [spark-hud](https://github.com/Mel0nidas/spark-hud) and [Claude Live Status](https://github.com/kromminga15-prog/Claude-Live-Status), show live state with motion. Matteo wants den to feel alive too. He also dislikes the narrow screen, which has facts both above and below the input.

A prototype compared five layouts in the real TUI (branch `prototype/lively`): one line below the input, facts at the top, a lit doorway next to the facts, and a room in the sidebar with either of the first two.

## Decision

### The layout

- **From 120 columns, the sidebar has the full height**, also next to the input. It has two parts:
  - **Info**, at the top: the room, the session, the model, the context and the widgets. It scrolls.
  - **Status**, at the bottom: the status items. It is always in view.
- **On a narrower screen, or with the sidebar hidden, one line under the input** shows the same items in short. The first item is at the left, the others at the right end. Items that do not fit are left out from the end, but a status item in the color `bad` goes before the others, because it tells of a problem. Ctrl+P or a click opens a panel with all items: the info in columns of about 40, each item in the column that is the shortest so far, and the statuses under a line.
- Nothing stands at the top of the screen.

### One list of items

- Each fact is an item, also those of den itself: room, session, model and context. `/widgets` shows, hides and orders all of them, for both screens. An item stays in its part, info or status.
- The list is saved as before, under `widgets` in `settings.json`. The ids of den start with `den/`, and those of status items with `status:`.
- An item of den that the saved list does not name stands before the others.

### Motion

- (Changed by [ADR 0032](0032-words-above-the-input.md): a word, not the tool.) **The rule above the input** tells what the agent does and for how long: `bash $ dart test · 12s`. A light runs along it during a turn. At the end it flashes and says `✓ done · 14s`, or `✗ stopped · 14s`. It replaces the `Working` line.
- **The room** is a picture in half blocks: a desk under a lamp, a window at night. The lamp is on while the agent works, and lines run over the screen on the desk. It shows only in the sidebar, and not on a screen of less than 26 rows.
- Bars slide to a new value.
- The option `motion` is `full` (the default), `calm` or `off`. At rest nothing moves, so den sends nothing to the terminal.
- The option `icons` adds icons of a nerd font. It is off by default, because a terminal cannot tell whether its font has them.

## Why

- The two parts of the sidebar have one meaning each: what den works with, and how the extensions are.
- One list means that the user learns one place, and that a wide and a narrow screen agree.
- Half blocks work in each terminal with colors. So there is one look to maintain, and no detection.

## Considered options

- **The kitty graphics protocol.** Sharper, but it needs a second look for the other terminals, and Nocterm sends a picture again with each frame. It stays open for real pictures, such as screenshots.
- **A mascot.** The [brand](../BRAND.md) has none. A room fits the name.
- **The room on a narrow screen.** It takes three rows, and 15 x 6 pixels do not read as a room.
- **An order for each screen.** Two lists to keep in step, for little gain.

## Consequences

- The input is 40 columns narrower next to the sidebar. A selection of the terminal over the input can include the sidebar. A drag inside den does not, and Ctrl+P hides the sidebar.
- The `position` of `den.ui.status` only sets the first order: `left` items come before `right` ones.
- The session name shows in the sidebar and in the panel, not in the line of a narrow screen.
