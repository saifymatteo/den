# Glossary

- **Core**: the den process that runs the agent loop, the event log, the meter, compaction and the extension host. It has no provider and no tools.
- **Room**: the environment the core gives the agent. Extensions furnish it.
- **Extension**: any unit that adds tools, providers, hooks, commands or UI points. Bundled tools are extensions too.
- **Bundled extension**: an extension in `extensions/` that the binary embeds through `lib/src/bundled.g.dart`. It loads before any `--extension` directory.
- **Provider**: an extension handler, registered with `den.provider`, that sends the derived history to a model and emits text, tool calls and usage.
- **Prelude**: the Lua file `lib/src/lua/prelude.lua` that runs first in each extension state. It defines the `den` API and `den.json`.
- **Hook**: a handler that an extension registers with `den.on` for a core event, such as `before_turn` or `stop`.
- **Transport**: how an extension talks to the core. Either Lua (in-process) or process (JSON-RPC over stdio).
- **Host function**: a core function that Lua extensions call, such as `den.proc`, `den.fs` or `den.http`.
- **Capability**: a permission that an extension declares to use a host function, such as `fs`, `proc`, `http` or `http.serve` (the loopback server of `den.http.serve`).
- **Client**: a UI that talks to the core through the client protocol. The TUI is the first client.
- **Event log**: the append-only JSONL file of a session. Entries link by `id` and `parent`.
- **Derived history**: the message list the core builds from the event log and sends to the model.
- **Meter**: the core's count of tokens against the model's context window.
- **Compaction**: shrinking the derived history by appending a `compact` event. The event log keeps everything.
- **Relay**: the loopback HTTP server of the `claude-code` provider. Claude Code sends its model request to it; the relay rewrites the request and forwards it upstream (ADR 0003).
