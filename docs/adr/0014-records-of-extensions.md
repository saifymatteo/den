# 0014: Extensions keep records in the session file

Status: accepted (2026-12-29). Changes the point of [ADR 0005](0005-provider-switch-mid-session.md) that signed thinking lives in memory only.

## Context

A provider finds a prompt in its cache only when the request starts with the same bytes as before. Some of these bytes are not in den's neutral history: the signed thinking of Claude, the place where a tool came or went, the text that Hindsight recalled. The extensions kept them in memory. So a restart or a `/reload` changed the request, and the whole context was written to the cache again: 17,760 tokens for a session of 25,000. pi has no such problem, because it saves the native message of each reply in its session file.

## Decision

- `den.record(data)` appends an entry `record` `{extension, data}` to the event log. An extension gets its own records of the active branch back as `records` in `session_start` and in the new event `branch`.
- The derived history stays neutral. A record reaches neither the model, nor a client, nor another extension.
- `claude-code` records the native content of each reply, and its track of tools and prompts when that changes. `http-providers` records the native content of replies with signed thinking. `hindsight` records what it put into the system prompt. (Not since [ADR 0024](0024-stable-system-prompt.md): it sends messages, which are in the log.)
- A switch to another provider still drops the native content (ADR 0005). It adds a record that says so.

## Why

- One mechanism serves a restart, `/reload`, `/resume`, `/fork` (the file is a copy) and `/tree` (the records follow the branch). Before, a reload and a fork each had a way of their own.
- The log stays append-only, and the core knows nothing of what a record holds.

## Consequences

- The cache of the provider decides how long this helps: a request of `claude-code` stays there for one hour.
- The session file grows: each reply is in it twice, and the tool definitions once for each change of them.
- A session from before this change writes its context again for up to two turns.
- A record must never hold a secret. The content of a reply is in the log anyway.
