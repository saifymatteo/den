# 0002: `claude -p` as a pure model

Status: accepted (2026-12-11, research [issue #4](https://github.com/saifymatteo/den/issues/4)); the rejection of the relay and the "no process reuse" consequence are superseded by [ADR 0003](0003-claude-code-relay.md)

## Context

den uses the Claude subscription through `claude -p` ([issue #2](https://github.com/saifymatteo/den/issues/2)). Claude Code must act only as the model. den holds the history, runs the tools and compacts.

Two problems were open. First, with `--input-format stream-json` each user line starts a new turn, so den cannot simply send its history. Second, den's tools must reach the model without a Node or Python runtime, because Windows must work.

The Pi extension `earendil-works/pi-claude-code` solves the first problem with a loopback HTTP relay. Claude Code sends its one Messages request to the relay through `ANTHROPIC_BASE_URL`. The relay rewrites the request from Pi's history and forwards it.

## Decision

### Start

The provider starts one `claude` process for each model request. The flags are:

```
claude -p --model <model> --input-format stream-json --output-format stream-json
  --verbose --include-partial-messages --tools "" --system-prompt-file <file>
  --setting-sources "" --strict-mcp-config --disable-slash-commands
  --max-turns 1 --permission-mode dontAsk --no-session-persistence
  --mcp-config '{"mcpServers":{"den":{"type":"sdk","name":"den"}}}'
```

The child environment removes `ANTHROPIC_API_KEY`. It sets `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`, `CLAUDE_CODE_DISABLE_CLAUDE_MDS=1`, `DISABLE_AUTO_COMPACT=1`, `CLAUDE_CODE_MAX_RETRIES=0`, `DISABLE_TELEMETRY=1`, `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` and `ENABLE_TOOL_SEARCH=false`. The probe for the model list leaves out `DISABLE_TELEMETRY` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`: with them, Claude Code lists fewer models, and without version numbers. The provider refuses to start when `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_BASE_URL` or a Bedrock, Vertex or Foundry switch is set, because these change the billing.

### History: zero-turn frames on stdin

1. The provider writes each message of the derived history as one stdin line (`{"type":"user"|"assistant","message":{...}}`).
2. It merges adjacent user content (text and tool results) into one user line.
3. It marks each user line except the last with `"shouldQuery":false`.
4. After each such line, it reads stdout until a `result` with `num_turns: 0`. Claude Code makes no API call for it.
5. The last user line has no flag. It starts the one real request.

Tool ids stay as den recorded them. Tool names get the prefix `mcp__den__`.

### Tool calls: an SDK MCP server, refused by permission

- `--mcp-config` declares an MCP server of type `sdk`. Claude Code talks to it over the same stdin and stdout, as `control_request` lines. There is no extra process, so no Node, no Python and no hidden mode of the `den` binary.
- The provider first sends `control_request` `initialize` with `sdkMcpServers: ["den"]`. Then it answers each `mcp_message` request: `initialize`, `notifications/initialized` and `tools/list` (den's tool schemas). A `tools/call` gets an error result, but it does not come.
- With `--permission-mode dontAsk`, Claude Code refuses the tool call itself, before the MCP server sees it. The stream then holds the `tool_use` block, a synthetic denied `tool_result`, and `result` `error_max_turns`. The process exits with code 1.
- The provider maps the `tool_use` to a den tool call and drops the denial. `error_max_turns` with a `tool_use` is a normal stop, not an error.

### Events

| stdout line | den provider event |
|---|---|
| `stream_event` `text_delta` | text delta |
| `stream_event` `thinking_delta` | thinking delta |
| `assistant` | final content blocks; a `tool_use` block is a tool call |
| `stream_event` `message_delta` | stop reason and output usage |
| `result` | end; usage; context window from `modelUsage.<model>.contextWindow` |
| `rate_limit_event` | billing check |
| `control_request` | answered by the provider, not shown |
| `system/*`, synthetic `user` | dropped |

### Errors

- `claude` is missing: the process does not start. The error says to install Claude Code.
- Not logged in: `claude auth status` exits 1 with `"loggedIn": false`. In the stream, an `assistant` line has `"error": "authentication_failed"`. The error says to run `claude auth login`.
- Overage: `rate_limit_event.rate_limit_info.isUsingOverage` is `true`. The provider stops with a billing error.

## Rejected options

- **Loopback HTTP relay (pi-claude-code).** It gives the cleanest request: den's exact history, and no text that Claude Code adds. But the Lua extension would need an HTTP server and an HTTPS client that streams, and the relay must parse and rewrite the request body. That is much code for milestone 1. It stays the upgrade path if the limits below become a problem.
- **Resume a session file (`--resume`).** den would have to write the private session format of Claude Code, and keep it in sync. That format can change in any release.
- **Stdio MCP server in a hidden mode of `den`.** It works: a 30-line Dart AOT server was tested on Linux. It is not needed, because the SDK server needs no process. It stays the fallback if Claude Code removes SDK servers in print mode.

## Consequences

- `den.proc` must support a process with a writable stdin while stdout streams, line by line, from Lua.
- The provider starts one fresh process for each request. There is no process reuse. Start costs about 0.2 s per replayed user line plus the start of Claude Code.
- The prompt cache still works across processes: a replay in a new process read 998 cached tokens and created none.

## Known limits

- Claude Code adds text that den does not control: an `# Environment` system message (working directory, platform, OS), a date and token-count message, and a `<system-reminder>` with the account email on the last user message or tool result. No setting turns off the email reminder. The model sometimes mentions it.
- Claude Code drops thinking blocks from replayed assistant messages. The model does not see its earlier thinking. Thinking signatures therefore cause no errors.
- The system prompt starts with Claude Code's own lines (billing header, "You are a Claude agent, built on Anthropic's Claude Agent SDK."), then den's prompt.
- Raw stdout holds the account email and organisation id. Recorded fixtures must be scrubbed.
- Windows was not tested by hand. On Windows, an npm install gives `claude.cmd`, which needs `cmd.exe` and argument escaping. A native install gives `claude.exe`.
- `shouldQuery`, `type: "sdk"` servers and the `control_request` protocol are not documented for the CLI. They come from the Agent SDK, and a Claude Code update can change them. The fixture tests catch a change in the stream format, but not in the CLI itself.

## Evidence

Claude Code 2.1.330, `--model haiku` (`claude-haiku-5-5`), Linux, 2026-12-11. A logging relay on `ANTHROPIC_BASE_URL` was used only to see the request that Claude Code sends.

| Test | Result |
|---|---|
| Plain prompt | `result` `success`, text streamed, `contextWindow` 1000000 |
| Tool prompt | one `message_start`; `tool_use` `mcp__den__read` with `{"path":"notes.txt"}`; `permission_denied`; `error_max_turns`; exit 1; no `tools/call` reached the server |
| Replay: user, `tool_use`, `tool_result` | zero-turn `result` in 0.2 s, then the answer from the tool result |
| Replay: two earlier rounds | correct answer from the history ("Ada", then "adA") |
| Replay with thinking, signature corrupted | accepted; the relay showed Claude Code removed the thinking block |
| Same history, new process | `cache_read_input_tokens` 998, `cache_creation_input_tokens` 0 |
| `CLAUDE_CONFIG_DIR=<empty>` | `auth status` exit 1, `loggedIn: false`; stream `authentication_failed` |
| SDK MCP server | `mcp_servers: [{name: "den", status: "connected", source: "sdk"}]` |

Recorded fixtures are in `test/fixtures/claude-code/`. Raw notes and scripts are outside the repository.
