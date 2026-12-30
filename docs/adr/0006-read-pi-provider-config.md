# 0006: http-providers also reads pi's models.json and auth.json

Status: replaced by [ADR 0023](0023-no-files-of-other-harnesses.md) (2026-12-30). Was accepted (2026-12-26)

## Context

`http-providers` reads `~/.den/providers.json`, a subset of pi's `models.json`. Its `apiKey` takes `$NAME` or `!command` and never a literal key (DESIGN, milestone 2), so a copied config cannot leak a key into a repository.

Matteo wants den to use any provider he already uses in pi, without a second config. His pi endpoints live in `~/.pi/agent/models.json`, and their keys in `~/.pi/agent/auth.json` (written by pi's `/login`). Both are private files in pi's own directory. pi allows literal keys there, and resolves `auth.json` before `models.json`'s `apiKey`.

## Decision

- `http-providers` also reads pi's `models.json` from `$PI_CODING_AGENT_DIR`, else `~/.pi/agent`. `"pi": false` at the top of `~/.den/providers.json` turns this off.
- An entry in both files is merged field by field; den's file wins. So den's file can complete a pi entry, for example give a `baseUrl` to a provider that a pi extension supplies.
- An entry that only pi's file has, and that lacks `baseUrl` or a supported `api`, is skipped without an error: it configures a pi built-in or a pi extension that den does not have.
- A model's own `api` counts when the entry has none, as in pi.
- The key of an entry: pi's `auth.json` first (`key`, or `access` while it has not expired), then `apiKey`.
- Values from pi's files follow pi's rules: `$NAME`, `${NAME}`, `!command`, or a literal. A literal key in den's own file is still rejected.
- Every key and header value, from any source, joins the list of secrets that error messages redact.

## Why

- One config for both harnesses. A copied entry already worked; now no copy is needed.
- The literal-key rule protects den's file, which a user may commit. pi's files sit in pi's private directory, and den only reads them, so the rule does not apply there.

## Consequences

- den depends on pi's file formats. A change in them can break the import; den's file still works.
- den reads `auth.json`, which holds every pi credential. It reads only the entry of each provider it registers.
- The `redact` extension does not know keys from `auth.json`. A literal key printed by a command (for example `cat auth.json`) is masked only if it has a known token format.
