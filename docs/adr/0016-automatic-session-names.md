# 0016: An extension names sessions, and the name of the user stays

Status: accepted (2026-12-29)

## Context

`/name` names a session, but nobody types it: of Matteo's first 18 sessions, none had a name. `/resume` then lists raw first prompts, and the terminal title says nothing about the work. pi solves this with the extension `pi-session-rename`.

## Decision

- A bundled extension, `session-rename`, off by default, names a session from its first typed prompt. An older session without a name gets one at its next prompt.
- `den.name(text)` sets the session name only while the session has none, and says whether it did. It needs no capability, because a name is only a label. The core removes control characters.
- `before_turn` gets `name` and `first_prompt`, so the extension reads no session file.
- The name comes from a `den -p` process without tools, as for subagents ([ADR 0011](0011-subagents.md)). The options are the model and the thinking level.
- Only the TUI gets names: a headless run and a subagent stay without one.

## Why

- The rule "only while there is no name" protects what the user typed, also when `/name` comes while the model still works. The log need not say who set a name.
- `den -p` works with every provider. With Claude Haiku a name took 1.2 s and about 550 tokens.

## Considered options

- **A command that names the session again.** `/name` does that already, and the user knows the topic best.
- **A new name when the topic changes**, as pi's `trigger: "latest"`. It costs a request for each prompt.
- **A host function for one model call.** Faster, but the core would run a provider outside a turn, with its own cancel, usage and errors. It can come later behind the same extension.
- **Fallback models.** The first prompt in `/resume` is a good enough fallback.

## Consequences

- The first prompt, up to 4,000 characters, goes to the model that names the session. It can be one of another provider than the session uses.
- When the topic changes, the name stays until the user types `/name`.
- A fork has the name `<name> (fork)` from its start, so the extension leaves it alone.
