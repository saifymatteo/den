# 0036: Ctrl+D deletes, and a second press confirms

Status: accepted (2027-01-02). Extends [ADR 0035](0035-options-with-names.md).

## Context

`/settings` deleted a name or a key when the user left its line empty. Nobody found that, and Enter on a stored API key, which shows as an empty line, deleted the key. Ctrl+X stops a job in `/jobs` and a subagent in `/agents`, and no list had a key to delete.

## Decision

- **Ctrl+D deletes the marked row, and Ctrl+X stops it**, in the menus of den and in the lists of extensions.
- **Enter also deletes a missing name of a checklist**, because turning it on and removing it are the same change. It asks too.
- **A delete needs a second press of the same key.** The first one shows what goes. Any other key only cancels.
- **An action of an extension asks for it with `confirm = true`.** den draws the question, so each list has the same one.
- **Ctrl+D in `/settings` always answers.** When it can delete nothing, den says why. A loaded provider without a number looked like a saved one that did not go away.
- **An empty line deletes nothing.**
- A stop has no confirmation: the user often needs it fast, and the output so far stays.

## Considered options

- **Ctrl+X for both.** The same key would lose something in one list and not in another.
- **A menu with yes and no.** It takes more keys and hides the row.

## Consequences

- Ctrl+D also exits den, but only from an empty input. A menu replaces the input, so the two never meet.
- An extension with `confirm` or Ctrl+D in a list fails in an older den.
- Nothing checks that a delete sets `confirm`: den cannot know what an action does.
