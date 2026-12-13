# den: design

`den` is a minimal agent harness: a room where an agent works. The core supplies the room. Extensions supply everything the agent uses in it.

Status: milestone 1 passed on 2026-12-12: den ran a real task in `/mnt/dev/Settings` (unit tests for `scripts/health.sh`, commit 19c2fc4) through the TUI, the `claude-code` provider and Hindsight. Open follow-ups: #21 (Hindsight like the pi client), #24 (review findings), #25 (models skip `edit`).

## Why den exists

- Pi is minimal and fits daily use. Its direction is the problem: upstream now promotes its own Radius provider.
- Pi-Bolt fixed the startup speed of Pi. Speed is not the reason for den.
- Maki failed as a replacement because the Pi setup (41 packages, Hindsight) was too large to port.
- den is both a daily driver and a learning project. A fork teaches little, because most things already work.
- One user: Matteo. Daily maintenance is acceptable.
- Pi-Bolt 1.4.1 (Pi 1.9.0) stays pinned as the fallback until den is ready.

## Principles

1. **The core is a room.** It has no provider, no tools and no UI logic of its own.
2. **Everything is an extension.** This includes bash, read, edit and write, as in maki.
3. **Freehand over prescription.** Follow [Microsoft FreeHand](https://microsoft.github.io/FreeHand/): a short prompt, a shell, and the model decides the workflow.
4. **Reliability over speed.** The model turn takes seconds. A millisecond of extension overhead does not matter.

## Platforms

Linux and macOS are first class. Windows is supported.

## Architecture

| Part | Language | Role |
|---|---|---|
| Core | Dart, AOT-compiled | Agent loop, event log, meter, default compaction, extension host |
| TUI | Dart + [Nocterm](https://nocterm.dev/) | First client. Same binary as the core. |
| GUI (later) | Flutter | Second client. Uses the same protocol. |
| Extensions | Lua (main), any language (process) | Tools, providers, hooks, UI points |

- The core runs headless. The TUI talks to it through the client protocol over an in-memory stream.
- `den` starts the core and the TUI in one process.
- `den serve` (planned, later milestone) exposes the same protocol on a socket for other clients.

## Extensions

A compiled Dart binary cannot load Dart code at runtime ([dart-lang/sdk#50406](https://github.com/dart-lang/sdk/issues/50406)). Extensions therefore use one of two transports:

1. **Lua, in-process.** Real Lua 5.4 through FFI. This is the default way to write an extension. Milestone 0 must prove it first (see [ADR 0001](docs/adr/0001-lua-extensions-gated-by-spike.md)).
2. **Process, JSON-RPC over stdio (planned, later milestone).** For code in other languages. Same pattern as LSP and MCP.

Both transports use the same extension API.

### Lua API, version 1

| API | Pi equivalent | Uses in Matteo's Pi packages |
|---|---|---|
| `den.tool(...)` | `registerTool` | 13 |
| `den.command(...)` | `registerCommand` | 21 |
| `den.on(event, fn)` | `pi.on` | 115 |
| `den.emit` / `den.on("ext:<name>")` (planned) | `pi.events` | 26 |
| `den.provider(...)` | `registerProvider` | 3 |
| `den.ui.status(...)` | status items | new |
| `den.ui.message(...)` (planned) | `registerMessageRenderer` | 5 |
| `den.key(...)` (planned) | `registerShortcut` | 9 |

- Events: `session_start`, `before_turn`, `tool_call`, `tool_result`, `compact`, `stop` (the agent stops; for example retain to memory).
  - A `tool_call` handler that returns `{block = "reason"}` blocks the call: the tool does not run and the model gets an error result with the reason. The first block wins.
  - A `tool_result` handler that returns a table `{content, is_error}` replaces the result; later handlers see the replacement.
- Host functions: `den.proc` (start a process, stream its output), `den.fs`, `den.http`.
- Each extension declares the capabilities it needs. The core grants nothing else.
- Custom TUI overlays are out of version 1.

### Bundled extensions

- `bash`, `read`, `edit`, `write`: Lua scripts on top of the host functions. If `edit` is hard to write in Lua, the API is wrong.
- `context`: adds the working directory, platform, date and the project's `AGENTS.md` (or `CLAUDE.md`) to the system prompt before each turn.

## Sessions

Follow [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/session.md):

- A session is an append-only JSONL event log.
- Each entry has an `id` and a `parent`, so branching and rewinding work.
- The core derives the model history from the log. The log is never rewritten.
- zstd compression can come later.

## Context management

Context management is part of the core: it manages the size of the room.

- **Meter:** the core counts tokens against the context window of the model.
- **Default compaction:** the core asks the current model for a summary, as Claude Code and Pi do.
- Compaction appends a `compact` event. The event replaces a range in the derived history. Nothing is deleted.
- The `compact` hook lets an extension change or replace the default.
- Deterministic compaction (as in [pi-blackhole](https://github.com/k0valik/pi-blackhole), without its memory workers) is an extension.

## Milestones

### Milestone 0: Lua spike

A throwaway test in `spike/lua-ffi/`. It is deleted when done. It must prove all of these on Linux, macOS and Windows:

1. A compiled Dart binary loads Lua 5.4 through FFI.
2. A Lua error is reported and does not crash the core.
3. An endless Lua loop is stopped by an instruction limit.
4. Lua calls an async Dart host function (start a process) and gets the result.
5. One call from Dart into Lua costs microseconds.

If any check fails, extensions use the process transport only.

### Milestone 1: first real task

Done when all of these work:

- Core and TUI.
- The 4 bundled tools.
- The `claude -p` provider extension: it uses the Claude subscription through `claude -p --output-format stream-json`.
- The Hindsight extension (Lua, HTTP): recall before each turn, retain on stop, reflect as a tool, start the daemon if it is not running. The API is in `~/.hindsight/coding-agents/dist/codex-hook.js`.
- The event log, the meter and the default compaction.

Then run one real task in `/mnt/dev/Settings` with den.

## Open items

- Domain: `den` is a common name. `den-ai.dev` is the candidate.
- Port order of the other Pi packages after milestone 1.
