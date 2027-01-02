# 0010: The /settings screen and options of extensions

Status: accepted (2026-12-28)

## Context

den had no place to set an option. Extensions read their configuration from places of their own: environment variables, files of pi, files of Hindsight. `web` read the 9router setup of pi, so nobody without that setup could use its search.

## Decision

- An extension declares its options in `extension.json`, under `settings`: `{"<key>": {type, label, description, default, choices, min, max}}`. The types are `bool`, `text`, `number` (whole) and `choice`.
- `den.setting(key)` gives the value, or the default. It works while the extension loads and needs no capability: an extension sees only its own options.
- The values are in `options.<extension>.<key>` of `<data dir>/settings.json`. Only a value that differs from the default is kept, so another one follows a later den.
- The core has options of its own under the name `den`: the model and the thinking level of a new den, and the context use at which it compacts.
- `/settings` in the TUI shows all of them, in one group for each extension (since 2026-12-29; one flat list before, too long with many extensions). Typing in the list of groups finds an option of any group. Each change is in the file at once, so a den that stops in the meantime loses nothing (since 2027-01-02; Esc in the list of groups saved before). Esc in that list applies the changes: when an option of an extension changed, den reloads once, as for `/extensions`. A reload that fails brings the old values back.
- (Replaced by [ADR 0012](0012-secrets-in-auth-json.md).) A secret is no option. It stays in `<data dir>/.env`, and the description of an option names the variable.
- `web` reads its own options and `WEB_API_KEY`, and nothing of pi or 9router.

## Why

- The core draws one screen from declarations, so an extension needs no UI code and no new API for dialogs.
- `settings.json` can live in a public dotfiles repository. A key in it would leak.

## Considered options

- **A `/<name> settings` command per extension, as in pi.** Each extension would need dialogs, and the user would have to know every command.
- **Live values without a reload.** Extensions register tools from their options while they load. A reload keeps one simple rule.

## Consequences

- Saving an option of an extension ends the background jobs, as each reload does.
- The options of an extension that is off do not show.
- `hindsight`, `mcp` and `http-providers` keep their own files for now.
