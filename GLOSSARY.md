# Glossary

- **Core**: the den process that runs the agent loop, the event log, the meter, compaction and the extension host. It has no provider and no tools.
- **Room**: the environment the core gives the agent. Extensions furnish it.
- **Extension**: any unit that adds tools, providers, hooks, commands or UI points. Bundled tools are extensions too.
- **Transport**: how an extension talks to the core. Either Lua (in-process) or process (JSON-RPC over stdio).
- **Host function**: a core function that Lua extensions call, such as `den.proc`, `den.fs` or `den.http`.
- **Capability**: a permission that an extension declares to use a host function, such as `fs`, `proc`, `http` or `http.serve` (the loopback server of `den.http.serve`).
- **Client**: a UI that talks to the core through the client protocol. The TUI is the first client.
- **Event log**: the append-only JSONL file of a session. Entries link by `id` and `parent`.
- **Derived history**: the message list the core builds from the event log and sends to the model.
- **Meter**: the core's count of tokens against the model's context window.
- **Compaction**: shrinking the derived history by appending a `compact` event. The event log keeps everything.
