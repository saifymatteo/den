# 0012: Secrets of den live in auth.json

Status: accepted (2026-12-28). Replaces the point "a secret is no option" of [ADR 0010](0010-settings-screen.md). Since [ADR 0023](0023-no-files-of-other-harnesses.md), `http-providers` takes no keys of pi. Since [ADR 0029](0029-options-declared-at-load.md), it has a secret for each endpoint.

## Context

A key for den, such as that of `web`, had to go into `<data dir>/.env` by hand, and then needed a `/reload`. The variables of that file also reach every child process, so each command of the model could read the key. pi keeps such keys in `auth.json`.

## Decision

- An option of an extension can have the type `secret`. `/settings` takes it on a hidden line and shows only `set` or `not set`.
- The value goes to `<data dir>/auth.json`, `{"<extension>": {"<key>": "<value>"}}`, never to `settings.json`. On Linux and macOS only the user can read the file (mode 600).
- `den.setting(key)` gives an extension its own secrets. No other extension gets them, except one with the new capability `secrets`: `den.secrets()` gives all of them. `redact` uses it to mask them in tool output.
- A secret never enters a client message from the core, the event log, an error or the environment of a process, unless its extension puts it there.
- `web` has the secret `key`, and `claude-code` the secret `token` (from `claude setup-token`). `WEB_API_KEY` and `CLAUDE_CODE_OAUTH_TOKEN` in the environment still work. The secret wins.
- `<data dir>/.env` stays, for variables that the commands of the model need.

## Considered options

- **The keychain of the system.** Safer at rest, but it needs one implementation for each platform, and Linux servers often have none. It can come later behind the same type.
- **pi's `auth.json`.** den would write into a file of pi, and pi refreshes its logins there.

## Consequences

- The file is plain text, as in pi. A command of the model runs as the user, so it can read the file. `redact` masks the values in its output, which is a safety net and no wall.
- `http-providers` still takes `$NAME` or `!command`, and the keys of pi.
