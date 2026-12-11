# claude -p fixtures

Recorded stdout of `claude -p` (Claude Code 2.1.330, `--model haiku`) with the flags of [ADR 0002](../../../docs/adr/0002-claude-p-as-pure-model.md). A fake `claude` executable replays them in tests.

| File | What it is |
|---|---|
| `plain.jsonl` | Plain reply. Stdin: `plain.stdin.jsonl`. |
| `tool_call.jsonl` | The model calls `mcp__den__read`; ends with `error_max_turns`, exit code 1. Stdin: `tool_call.stdin.jsonl`. |
| `tool_result.jsonl` | Follow-up after the tool result: a zero-turn `result`, then the answer. Stdin: `tool_result.stdin.jsonl`. |
| `thinking.jsonl` | Reply with a thinking block and a signature. |
| `logged_out.jsonl` | Run without a login (`authentication_failed`), exit code 1. |

The stdin files hold only the history lines. The real provider also sends a `control_request` `initialize` first and answers each `control_request` (see the ADR); the `control_request` lines in the stdout files show what to answer.

The account email, the organisation id and paths were replaced (`user@example.com`, zero UUID, `/work`, `/home/user`).
