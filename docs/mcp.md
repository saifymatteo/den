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

1. Add the server: a `command` to start, or a `url`.
2. When it needs a token, put it into `~/.den/.env`, such as `DOCS_TOKEN=your_token_here`. Name it in `env` or `headers` as `${DOCS_TOKEN}`. A value can also be `!command`, for what a command prints. ⚠ Every command that the agent runs can read the variables in `.env`.
3. Type `/reload`.
4. Type `/mcp`. It shows the state of each server.

`/mcp off time` turns a server off, `/mcp on time` turns it on again, and `/mcp restart time` starts it again.

The model gets every tool of each server that is on, and each tool takes room in the context. So turn off what you do not use.

The [schema](../schemas/mcp.schema.json) lists all fields, such as `cwd` and `timeout`. den reads no other file for servers. It has no OAuth sign-in yet.
