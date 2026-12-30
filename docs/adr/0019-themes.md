# 0019: Themes are named palettes, chosen with /theme

Status: accepted (2026-12-29). Adds to [ADR 0018](0018-a-look-of-its-own.md).

## Context

The look of ADR 0018 has fixed colors. Matteo wants to choose them, with common themes built in.

## Decision

- A theme is 14 colors by role, such as `accent`, `good` and `tool_background`. It changes no layout.
- Built in: `den` (the default), `catppuccin-latte`, `catppuccin-mocha`, `dracula`, `gruvbox-dark`, `nord` and `tokyo-night`.
- `/theme` lists them, and the screen shows the marked one at once. `/theme <name>` sets one. The name is the option `theme` of den in `settings.json`, so `/settings` has it too.
- A file `~/.den/themes/<name>.json` adds a theme. It names a built-in `base` and only the colors that differ. A wrong file gives a warning and no theme.
- An extension gives a color by name (`accent`, `good`, `warning`, `bad`, `info`, `dim`), which follows the theme, or as `#rrggbb`, which stays. The bundled extensions use names, except the usage of `claude-code`.
- A theme does not set the background of the screen or the text of replies. Both stay those of the terminal. Text on a band has a color of the theme.

## Why

- The terminal can have a color or a picture of its own, and the user already chose a readable text for it.
- The core only keeps the name of the theme and sends it. What a theme is belongs to the TUI; another client can do something else with the name.

## Considered options

- **Themes as extensions, with `den.ui.style`.** Each preset would be an extension to turn on, two could be on at once, and there would be no preview.
- **Colors of the terminal (ANSI) only.** They follow the terminal without a setting, but have no tints for the bands.

## Consequences

- A theme for a light terminal is hard to read on a dark one, because the text of replies stays that of the terminal.
- `den.ui.style` still wins over the theme.
