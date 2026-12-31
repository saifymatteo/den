# 0029: Options that an extension declares while it loads

Status: accepted (2026-12-31). Extends [ADR 0010](0010-settings-screen.md). Changes the point of [ADR 0012](0012-secrets-in-auth-json.md) that `http-providers` takes only `$NAME` or `!command`.

## Context

`/settings` is where a user sets keys, but it had no place for the key of an endpoint. An endpoint without `apiKey` failed with status 401, and nothing in den said where the key goes. The options stand in `extension.json`, and `http-providers` knows its endpoints only after it read `providers.json`.

## Decision

- `den.setting(key, declaration)` declares an option and gives its value. The declaration has the fields of `settings` in `extension.json`. It works only while the extension loads, once for each key.
- `/settings` shows the declared options after those of `extension.json`, in the group of the extension.
- `http-providers` declares a `secret` for each endpoint, with the name of the endpoint as its key. The value goes to `auth.json` as any secret, so `redact` masks it.
- The secret wins over `apiKey`, as in the other extensions. `apiKey` stays, for keys from the environment or a password manager. It still never takes a literal key.
- A 401 for a request without a key names `/settings`.

## Considered options

- **A `/login` command, as in pi.** A second place for keys beside `/settings`.
- **A literal `apiKey` in `providers.json`.** That file can live in a public dotfiles repository. A key in it would leak.
- **The core reads `providers.json`.** The core would know one extension.

## Consequences

- An endpoint that is new in `providers.json` shows in `/settings` after a `/reload`.
- The key of a removed endpoint stays in `auth.json`, as that of a removed extension does.
- The option `settings` of `den test` takes only the options of `extension.json`.
