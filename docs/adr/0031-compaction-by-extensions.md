# 0031: An extension can compact without the model

Status: accepted (2027-01-01).

## Context

DESIGN.md says that deterministic compaction is an extension. The `compact` hook could not do it well:

- It runs after the model wrote a summary, so an extension that needs none still paid and waited for it.
- den cuts only before the last user prompt. In a long turn nothing is left to compact after the first time, and the context runs full. Turns of 600 KB happen.
- An extension could not ask the model for anything before the compaction. `before_turn` runs once in a turn, and `den.prompt` starts a new turn when the running one has no further tool call.

The first user is `checkpact` of den-extensions. It asks the model for a checkpoint when the context is almost at `compact_at`, and compacts up to that point.

## Decision

- **`before_compact`** gets the derived history and answers with `{summary, keep}`, or with `false` to wait. `keep` is the number of the first message that stays. The first answer counts.
- **`before_reply`** runs before each call of the model and can add `{message = text, label = text}`, a `message` entry as in [ADR 0024](0024-stable-system-prompt.md). Unlike one of `before_turn`, clients always show it, as a prompt of the extension: it changes what the model does in the middle of a turn, so the user must see it.
- den ignores `false` for `/compact` and when 95 % of the context window is in use, so no extension can run a session into the limit.
- The compaction by the model stays the default, and what den does when a handler fails or returns nil.
- `compact` still runs after each compaction. `hindsight` resets its state there.

## Rejected options

- **Run `compact` before the model.** Its handlers get the summary, so each existing one would break.
- **The id of a tool call or a log entry for `keep`.** Ids of calls can repeat, and the messages of the history have no entry id.
- **A host function `den.compact()`.** The user chose the limit with `compact_at`. An extension prepares for it and does not move it.
- **A checkpoint in the core.** One extension can supply it.

## Consequences

- A cut inside a turn takes the prompt of that turn away. The summary of the extension has to carry it.
- After such a cut, the history can have no prompt at all. The default compaction then summarizes all of it.
- A handler for `before_reply` runs often, so it must be fast, and it must return a message only once: `sent` tells it what the model still has.
