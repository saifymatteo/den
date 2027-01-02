# 0024: The system prompt stays the same in a session

Status: accepted (2026-12-30). Changes one point of [ADR 0014](0014-records-of-extensions.md): `hindsight` no longer records what it told the model.

## Context

A provider keeps the start of a request in its prompt cache. The system prompt is near that start, so a change of it loses the cache of all that follows.

`before_turn` handlers could only add to the system prompt. Three texts there changed during a session: the date (`context`), the recalled memory, and a reminder every few turns (both `hindsight`). What one change cost:

- `claude-code`, on a model that takes system messages in the conversation: den sent the whole new system prompt again as such a message, and it stayed in the context. With the instructions, the list of skills and the memory of Matteo's setup, that is about 7,600 tokens for each change (an estimate: 30,000 characters, 4 for a token).
- `claude-code` on another model, such as Haiku, and `http-providers`: the whole conversation went into the cache again. In a session of 100,000 tokens, that is about 100,000 tokens for a new date of 9 tokens.

Two sessions in the same directory could not share the start of the request on two days, or with two memories.

The Hindsight client for pi has no such problem: it answers `before_agent_start` with a hidden message in the conversation, and never changes the system prompt.

## Decision

- A `before_turn` handler returns a text for the system prompt, as before, or `{message = text}`. The first is for what never changes in a session: the working directory, the platform, the instructions, the list of skills.
- The core appends each message to the event log as an entry `message` `{extension, text}`, after the `user` entry of the turn. It never changes or moves.
- The derived history adds the text to that user message, as a text block of its own with the field `extension`. So the roles alternate, and each later request has the same bytes at that place: after a restart, `/reload`, `/resume`, `/fork` and `/tree`.
- A handler can also return `{parts = {{title, text}, …}}` for the system prompt (added 2027-01-02). den joins the texts with a blank line, so the request has the same bytes as with one text. The titles are only for `/context`.
- `before_turn` gets `sent`: the messages of this extension that the model still has. An extension compares it with what it wants to say. It needs no state of its own to know that a compaction or `/tree` took a message away.
- Clients do not get the entries. `/context` shows each as a part `message · <extension>`, at its place in the conversation.
- `context` sends the date as a message, and `hindsight` its guide, memory and reminder.

## Why

- The same rule serves each provider, and none of them had to learn of it. A warm `claude` process stays too: the message is part of the next user line.
- A message is in the log, so a restart needs no record that repeats it.

## Rejected options

- **A user message of its own.** Two user messages in a row are an error for some APIs, and the providers of den merge them anyway.
- **A system message in the conversation.** Only some models of Claude take it, and other APIs differ.
- **The text inside the prompt, with a `prompt` handler.** This works today. But the text and the prompt become one: `/tree`, the session name, the retained memory and the transcript then need to take them apart again.
- **A record per extension that keeps the old system prompt the same**, as `hindsight` had. It keeps the bytes over a restart, but new text still changes them.
- **Tell the date only once.** A session that goes on for days then has a wrong date.
- **An event for "your message is gone"** in place of `sent`. Each extension would need the same state, and `/reload` loses it.

## Consequences

- Old session files open as before. The first turn after the update has a new system prompt, once, and gets the date and the memory as messages. An older den ignores `message` entries.
- `history`, `messages` of `compact` and the request of a provider can have several text blocks in one user message. A provider that joins them needs a separator. An extension that reads what the user wrote skips blocks with `extension`; `hindsight` does, or it would learn from its own memory.
- A message stays in the context until a compaction, so a text that comes often fills it. A handler returns only what is new.
- `/reload` after an edit of `AGENTS.md` still changes the system prompt. That is what the user asks for.
- `test.event("before_turn", …)` returns `{system, messages}`.

## Measured

The 4-call session of [ADR 0003](0003-claude-code-relay.md) on Haiku, 2026-12-30, Claude Code 2.1.358. The build of this change ran first.

| Call | Before: `cache_read` | `cache_write` | After: `cache_read` | `cache_write` |
|---|---|---|---|---|
| 1 | 1,193 | 5,832 | 0 | 7,027 |
| 2 | 7,025 | 75 | 7,027 | 96 |
| 3 | 7,100 | 30 | 7,123 | 30 |
| 4 | 7,130 | 77 | 7,153 | 93 |

Both have the shape that we want: each call reads all that came before. In call 1, "before" found 1,193 tokens that the other run had just written. The rest of the difference is the length of the replies (55 and 55 tokens before, 77 and 71 after). Nothing changes the system prompt in this short session, so it shows that the new form costs nothing, not what it saves. The tests with the fake Claude and the fake Anthropic API show that the start of the request stays the same over a new day, a memory, a reminder, a restart and a `/reload`.
