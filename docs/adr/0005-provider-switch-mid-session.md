# 0005: Switch the provider in the middle of a session

Status: accepted (2026-12-16, #52; proposed 2026-12-13, milestone 2 grilling). [ADR 0014](0014-records-of-extensions.md) keeps the provider's own data in the session file, beside the neutral history.

## Context

In milestone 1, the provider is fixed at start (`--provider`). Milestone 2 adds `/model`. It lists the models of every provider, for example `claude-code` and the endpoints in `~/.den/providers.json`. Matteo wants to change the provider in the middle of a session, not only the model.

A provider can keep data that only it can replay. `claude-code` replays the model's signed thinking, and it does this only when its own projection of the history matches (ADR 0003).

## Decision

- `/model` can switch to any `provider/model`. The switch applies from the next turn.
- The core appends a `model` entry to the event log with the provider, the model and the thinking level. `/resume` continues on the last `model` entry.
- The derived history stays neutral: text, tool calls, tool results and thinking text. It holds no provider-specific fields.
- Each provider drops what it cannot replay. Example: `claude-code` drops signed thinking that another provider wrote, or that comes from before a switch.
- The meter uses the context window of the current provider after each switch.

## Why

- den keeps the history, and the provider is only the model (ADR 0002). A neutral history makes a switch free for the core.
- The alternative, one provider per session, forces a new session for each switch. That loses the work context, and pi does not force it either.

## Consequences

- A switch can make the history larger than the new model's context window. The core then compacts before the next turn, as it already does near the limit.
- A switch invalidates the provider's prompt cache, so the first turn after a switch costs more.
- Each new provider needs a test: the provider receives a history that another provider wrote, and the turn succeeds.
