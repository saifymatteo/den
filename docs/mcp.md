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

## Keep the tools out of the context

The model gets every tool of each server that is on, and each tool takes room in the context. Turn off what you do not use, or install `codemode`:

1. Run `den install git:github.com/saifymatteo/den-extensions codemode`.
2. Give each server in `mcp.json` a `description` of one line, such as `"Search and read the product documentation"`.
3. Type `/reload`.

With `codemode`, the model gets only one line for each server: its name and the description. It looks up the tools in a script when it needs them, and calls them there. `/context` shows what the model gets.

- The first prompt does not wait for these servers. A script that needs one waits for it, a minute at most.
- To show all tools of one server to the model, as without `codemode`, set `"direct": true` for it. Do this for a small server that you use all the time.
- den puts your changes with `/mcp` into the conversation, and a change of `mcp.json` into the system prompt at the next `/reload`. ⚠ After that reload, the next prompt costs more, because the provider reads the whole conversation again.
- A subagent with a list of `tools` gets a server only when the list names a tool of it, such as `mcp__docs__search`. Add `codemode` to the list to keep these tools out of its context.
- A script gets a result of up to 4 MB. A call of the model itself gets the first 50 KB.

## All fields

The [schema](../schemas/mcp.schema.json) lists all fields, such as `cwd` and `timeout`. den reads no other file for servers. It has no OAuth sign-in yet.
