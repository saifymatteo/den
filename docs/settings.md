# Settings, themes and keys

Change the options, colors, keys and sidebar of den with a command, or edit their files:

- [Settings](#settings)
- [Themes](#themes)
- [Keys](#keys)
- [Sidebar](#sidebar)
- [Schemas](#schemas)

## Settings

Type `/settings` to change the options of den and of the extensions that are on. Each of them has a group, which says what it does. Enter opens a group, or type to find an option in any group. Enter changes an option, and den saves each change at once. Esc goes back, and Esc in the list of groups closes `/settings`. The changes take effect then, because most of them need a reload.

`Top-level tools` of `den` is a checklist of all tools that are loaded, also those of MCP servers. The calls of a tool with `[x]` always show in the conversation, and a closed group of calls does not hide them. An extension can turn on its own tools, and your choice wins. This change shows at once.

Some options have a row for each name, such as the skills. In a checklist, `[x]` is on, and Enter turns a name on or off. In a list of numbers, Enter changes the number of a name. For numbers of providers, `+ add models` lists all models. `router/cx/gpt-6` is for that model only, `router/cx/` for all models of `router` that start with `cx/`, and `router` for all its models. The most exact name wins.

den marks a name that you saved but that is not there now: `provider not loaded`, `extension not installed`, `tool not loaded`, or `not available now` for others, such as a skill of another project.

Ctrl+D removes a number, a stored key or token, or a name from a checklist that is not there now. Enter on such a name does the same. Press it again to confirm; any other key cancels. When there is nothing to remove, den says why: a loaded provider keeps its row without a number.

The options are in `~/.den/settings.json`, by extension. `den` has those of den itself:

```json
{
  "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/settings.schema.json",
  "options": {
    "den": { "theme": "nord", "compact_at": 60, "motion": "calm" },
    "skills": { "off": ["tdd", "pdf"] }
  }
}
```

`top_level_tools` of `den` has only the tools that you changed, such as `{ "bash": true, "ask_user": false }`.

The [schema](../schemas/settings.schema.json) lists all options of den with their values. `den list` shows the names of the extensions. The options of an extension are under `settings` in its `extension.json`.

`/settings` takes keys and tokens too. It keeps them in `~/.den/auth.json`, which only you can read. Never put one into `settings.json`.

## Themes

Type `/theme` to choose the colors: `den`, `catppuccin-latte`, `catppuccin-mocha`, `dracula`, `gruvbox-dark`, `nord` or `tokyo-night`. It shows the marked theme at once.

To make your own theme:

1. Put the colors that differ from a built-in theme into `~/.den/themes/<name>.json`, such as `~/.den/themes/ember.json`:

   ```json
   {
     "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/theme.schema.json",
     "base": "dracula",
     "accent": "#ffb86c",
     "tool_background": "#2f3142"
   }
   ```

2. Type `/theme` and choose it.

The colors are `accent`, `extension`, `good`, `warning`, `bad`, `info`, `link`, `code`, `dim`, `line`, `prompt_background`, `extension_background`, `tool_background` and `band_text`. Each is `#rrggbb`. The background of the screen and the text of replies stay those of your terminal.

## Keys

Type `/keys` to change a key, or to give a command a key. The keys are in `~/.den/keybindings.json`, by action or by command:

```json
{
  "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/keybindings.schema.json",
  "app.session.new": "alt+n",
  "app.thinking.cycle": ["shift+tab", "alt+t"],
  "app.clipboard.pasteImage": [],
  "/compact": "f5"
}
```

An empty list removes the key. A letter needs `ctrl`, `alt` or `super`. Your key wins over a default one. The [schema](../schemas/keybindings.schema.json) lists all actions with their default keys.

## Sidebar

From 120 columns, a sidebar shows the session, the model, the context, the widgets of extensions and, at its bottom, their statuses. On a narrower terminal, they are one line under the input. Ctrl+P shows or hides them.

Type `/widgets` to order them and to turn one off. An extension adds its own: see [Status items, widgets, images and style](extensions.md#status-items-widgets-images-and-style).

## Schemas

Each JSON file that you can edit has a schema, so your editor completes the names and marks mistakes. Put `$schema` first in the file, as in the examples here. den ignores that line and keeps it. A new `settings.json` or `keybindings.json` has it already.

| File | Schema |
|---|---|
| `~/.den/settings.json` | [settings.schema.json](../schemas/settings.schema.json) |
| `~/.den/auth.json` | [auth.schema.json](../schemas/auth.schema.json) |
| `~/.den/keybindings.json` | [keybindings.schema.json](../schemas/keybindings.schema.json) |
| `~/.den/mcp.json` | [mcp.schema.json](../schemas/mcp.schema.json) |
| `~/.den/providers.json` | [providers.schema.json](../schemas/providers.schema.json) |
| `~/.den/themes/<name>.json` | [theme.schema.json](../schemas/theme.schema.json) |
| `extension.json` of an extension | [extension.schema.json](../schemas/extension.schema.json) |
| `collection.json` of a collection | [collection.schema.json](../schemas/collection.schema.json) |

After a change by hand, use `/reload`.
