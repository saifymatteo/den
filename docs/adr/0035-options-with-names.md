# 0035: Options that hold several names

Status: accepted (2027-01-02). Extends [ADR 0010](0010-settings-screen.md) and [ADR 0029](0029-options-declared-at-load.md).

## Context

Three options held several names in one `text` with commas: the skills that are off, the extensions that are off in subagents, and the minutes for each provider in `checkpact`. The user had to know the names and type them without a mistake. Nothing showed a wrong name, or a provider that was missing. Each extension had a parser of its own.

## Decision

- **Two new types.** `/settings` draws both, so an extension needs no UI code.
  - `list` is a checklist, as `/extensions`: `[x]` is on. The value is an array of the names that are **off**, so a new name starts as on.
  - `numbers` has one row for each name, with a whole number. The value is an object. A name without a number is not in it. The user can add a name. For `from = "providers"`, den lists all models, as `/model` does, and the groups of a router first. `router/cx/gpt-6` means that model only, and `router/cx/` all models that start with it. A name without the `/` at the end covers no other model, so a variant such as `gpt-6-review` never gets a number that nobody gave it.
- **The names come from one of three places:** `choices` in `extension.json`, `from` for names that den knows (`extensions` or `providers`), or `den.setting(key, {choices = names})` while the extension loads. In the last case `extension.json` still declares the option, so the JSON schema and `den test` know it.
- **A saved name that is not among the choices stays.** It shows in the color of a warning with what is wrong, such as `provider not loaded`: a skill can be missing on one machine only. Ctrl+D removes it ([ADR 0036](0036-delete-with-ctrl-d.md)).
- **A default that the user did not change does not show while its provider is not loaded.** Nobody typed that name. It counts again when the provider loads.
- **`openai/` is `openai`** in numbers of providers, because both mean all its models. When a file has both, the one with the `/` wins: only the user can have typed it.
- **den reads the text with commas of an older den.** It writes the new form when the option changes.
- **Rule for every extension, bundled or not:** several names are a `list`, a number for each name is `numbers`. A `text` holds one value.

## Considered options

- **Completion in the text line.** The user would still not see what is on.
- **A check in `den test` for commas in a description.** It guesses, and an author who never writes the word passes it.
- **A `list` that holds the names that are on.** No extension needs it yet. It can become a field of `list`.
- **A key that turns all names on or off.** `/extensions` has none, and typing finds a name.

## Consequences

- An extension that uses the new types fails to load in an older den, with an error that names the type.
- The rule is only written: nothing stops a `text` with commas.
- An extension with `from = "extensions"` does not get its own name as a choice.
