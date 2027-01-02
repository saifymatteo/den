# MCP servers

A server of the Model Context Protocol (MCP) gives the model the tools of a service. Put the servers into `~/.den/mcp.json`, in the format that other clients use:

```json
{
  "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/mcp.schema.json",
  "mcpServers": {
    "time": { "command": "uvx", "args": ["mcp-server-time"] },
    "docs": { "url": "https://example.com/mcp", "headers": { "Authorization": "Bearer ${DOCS_TOKEN}" } }
  }
}
```

⚠ Every command that the agent runs can read the variables in `~/.den/.env`, including a token that you put there.

To add a server:

1. Add it under `mcpServers`, with a `command` to start or a `url`.
2. When the server needs a token, put the token into `~/.den/.env`, such as `DOCS_TOKEN=your_token_here`. Name it in `env` or `headers` as `${DOCS_TOKEN}`. A value can also be `!command`, for what a command prints.
3. Type `/reload`.
4. Type `/mcp`. It lists the servers with their state, which changes while a server starts.

In the list, Enter turns the marked server on or off, and Ctrl+R starts it again. When a server does not start, you see why. `/mcp off time`, `/mcp on time` and `/mcp restart time` do the same without the list.

The model gets every tool of each server that is on, and each tool takes room in the context. So turn off what you do not use.

The [schema](../schemas/mcp.schema.json) lists all fields, such as `cwd` and `timeout`. den reads no other file for servers. It has no OAuth sign-in yet.
