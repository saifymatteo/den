# 0004: The rich look lives in extensions

Status: replaced by [ADR 0018](0018-a-look-of-its-own.md) (2026-12-29). Was accepted (2026-12-17, #56: `den.ui.style` and `den-look`; proposed 2026-12-13, milestone 2 grilling)

## Context

Matteo's pi looks rich: tinted prompt bands, framed code blocks, durations under replies, a `● READY › model · level` bar, a Claude usage footer and a side panel. Pi itself does not draw any of this. Pi's default look is plain, and his pi extensions (`pi-atelier`, `pi-codeblock-borders`, `pi-compact-tools` and others) add the rest. maki has a plain look too.

The easy path is to build the rich look into den's TUI, because Matteo is den's only user.

## Decision

- The TUI draws a plain default look: markdown replies, tool groups, an input line between two rules and a 2-line footer.
- Everything beyond that comes from extensions, through look APIs: `den.ui.status` with a position, and `den.ui.style`.
- A bundled extension, `den-look`, rebuilds Matteo's pi look with these APIs. To get the plain look, turn it off.
- Side panels, `den.ui.message` and custom renderers wait for a later milestone.

## Why

- The core stays a room (DESIGN.md, principle 1). A look is a UI point that one extension can supply.
- When `den-look` can rebuild the pi look, the look APIs are proven complete. If it cannot, the APIs are wrong. This is the same test as "if `edit` is hard to write in Lua, the API is wrong".

## Considered options

- **Build the rich look into the TUI.** This is faster for milestone 2. We rejected it, because every later look change would need a core change, and other users would get Matteo's taste as the only choice.
- **Themes as files.** We rejected this for now. A style table from an extension covers the need, and a theme file format can come later on top of `den.ui.style`.

## Consequences

- Milestone 2 has more API work than a hard-coded look would need.
- A test with no extensions loaded must show the plain look.
