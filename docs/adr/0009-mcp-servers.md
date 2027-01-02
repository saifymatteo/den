# 0009: MCP servers through a bundled extension

Status: accepted (2026-12-28). [ADR 0023](0023-no-files-of-other-harnesses.md) replaces the point that pi's `mcp.json` counts too: only den's file counts. [ADR 0040](0040-an-extension-calls-a-tool.md) defers the tools while the model has `codemode`.

## Context

Matteo uses MCP servers in pi, set up in `~/.pi/agent/mcp.json`. den had no MCP client. The protocol changed on 2026-07-28: requests carry their version in `_meta`, and the `initialize` handshake and HTTP sessions are gone. Most servers still speak an older version.

## Decision

- A bundled extension, `mcp`, is the client. It is Lua on top of `den.proc` and `den.http`. It is on by default and does nothing without a config.
- `<data dir>/mcp.json` holds the servers, in the format other clients use. pi's `mcp.json` counts too; an entry in both is merged field by field and den's file wins, as for providers ([ADR 0006](0006-read-pi-provider-config.md)). `/mcp on` and `/mcp off` write only den's file.
- den speaks 2026-07-28 and the versions with a handshake. It sends `server/discover` first, and falls back to `initialize` on any answer but a modern one, on silence, and when the server exits.
- Each tool of a server that is on goes to the model as `mcp__<server>__<tool>`, cut to 50 characters, the limit of `claude-code`.
- Two host functions are new: `den.remove_tool` takes back a tool, and `den.cancelled` tells a tool that waits in `den.sleep` that the user pressed Esc.

## Considered options

- **Tools behind a search, as pi does.** It saves context when a server has many tools, but the model needs one more step for each. It can come later; until then, turn off servers you do not use.
- **An `mcp.json` in the project.** A cloned repository could then start programs. That needs project trust, which den does not have.

## Consequences

- No OAuth yet: a remote server needs a token in `headers`.
- Not supported: the SSE transport of 2024-11-05, resources, prompts, sampling, elicitation, and images in results.
- A server runs with the rights of the user and gets the environment of den, `<data dir>/.env` included.
- Tool descriptions and results come from the server. Like a web page, they can carry instructions for the model.
