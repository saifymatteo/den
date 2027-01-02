# 0040: An extension calls a tool

Status: accepted (2027-01-02). "Deferred tools" came on the same day.

## Context

A script of the coming extension `codemode` calls several tools and gives the model only what matters. An extension had no way to call a tool of another one. A copy of `read` or `bash` inside the extension would go around the handlers that protect the user, such as `redact`.

## Decision

- **A tool makes inner calls through its `call`.** `call.run(name, input)` calls one tool and returns `{content, is_error, images}`. `call.run_all({{name, input}, …})` makes several calls at the same time and returns the results in the same order.
- **An inner call takes the path of a call of the model.** `tool_call` handlers can block it, `tool_result` handlers change its result, and `--tools` limits it. Both events have `parent`, the id of the call whose tool made it, so a handler can tell the two apart.
- **A failed, blocked or unknown tool is a result with `is_error`**, as the model gets it. Only a wrong use and a cancel raise an error.
- **The capability is `tools`.** With it, an extension without `proc` can run commands through `bash`, so the user must see it before an install.
- **`den.tools()` lists the tools** that the extension can call, with their descriptions and parameters. It needs no capability, because it changes nothing and tells no secret.
- **Inner calls are entries of their own types**, `inner_call` and `inner_result`, in the event log. All that den derives for the model (the history, the meter, `/context`, a compaction) knows nothing of these types, so an inner call cannot reach the model by mistake. Only the calling tool decides what the model gets.
- **Clients get the messages `tool_call`, `tool_output` and `tool_result`**, with `parent` in the first and the last. A client that does not know `parent` shows a normal call.
- **An inner call never outlives the call that made it.** When the function of the tool returns, den takes no more inner calls from it and waits for those that still run. So the log always has an inner call between its parent and the result of that, and never in another turn or session.
- **A cancel stops inner calls as it stops a call of the model**: den kills their processes and closes their requests. Then `call.run` raises `cancelled`, also for each later call, so the tool ends too.

### Deferred tools

Each tool of an MCP server took room in every request, also when the model never used it. With a tool that runs scripts, the model can look a tool up when it needs it.

- **Two fields of `den.tool` decide it, and the core names no extension.** `deferred = "<group>"` marks a tool that can wait, such as one of an MCP server. `finds_deferred = true` marks a tool that finds and calls such tools for the model, such as `codemode`.
- **The request leaves out the deferred tools while the model has a tool that finds them.** The core decides this again for each request. So without `codemode`, or for a subagent whose `--tools` does not name it, the tools are in the request as before.
- **A deferred tool stays a normal tool in all else.** `call.run` and `den.tools()` have it, handlers see its calls, and `--tools` limits it. A call of the model itself works too.
- **`den.deferred_tools(group)` gives the list to the tool that looks.** It fires the event `deferred_tools` first. A handler can wait there for a server that still starts, and its answer says why tools are missing.
- **The extension that defers its tools names the groups in the system prompt.** `mcp` has one line for each server. The line has only what `mcp.json` says, never the state of the server or its tools. So the request stays the same when a server connects late, drops or changes its tools.
- **A change in the session is a turn message** ([ADR 0024](0024-stable-system-prompt.md)): after `/mcp off`, the model gets the new list after the next prompt. ⚠ One exception: a `/reload` or a restart after `/mcp off` or `/mcp on` makes the lines from `mcp.json` again. The system prompt then changes, and the next request writes the whole context into the cache again.
- **A call for a server that still starts waits in the `tool_call` handler of `mcp`**, which runs before the core looks for the tool. When the server did not start, the handler blocks the call, and the reason says why.
- **`call.parent` tells a tool that another tool calls it.** `mcp` cuts a result for the model at 50 KB, but gives one of up to 4 MB to a script, which can filter it. A cut JSON is of no use there, so a longer result is an error.
- **`session_start` has the names of `--tools`**, so `mcp` names no server whose tools this den cannot call.

## Considered options

- **A search tool that puts the tools it found into the request**, as `tool_search` of pi. It needs one more call of the model for each search, and only some APIs add a tool without writing the whole context into the cache again.
- **The tools of a server in the line of the system prompt.** They are only known after the connect, so the line would change, and each change costs the cache of the whole conversation.
- **`mcp` asks whether `codemode` is there and registers its tools or not.** Then nothing could call them, and `mcp` would know the name of another extension.

- **`den.call_tool(name, input)`, for any code.** A call from a command or a `stop` handler has no call in the transcript to stand under, and no turn that a cancel stops. Nothing needs it today. The function can come later, and `call.run` stays as it is.
- **The entry types `tool_call` and `tool_result` with a `parent`.** Each place that reads the log for the model would have to leave them out, and one that forgets it sends the wrong history and loses the prompt cache.
- **Only `call.run`, with `den.task` for calls at the same time.** It works, but each author would write the same loop that waits for the end of the tasks.
- **A rule in the core for tools that nobody may call**, such as `ask_user`. The extension that offers scripts knows which ones make no sense there.

## Consequences

- A handler of `tool_call` or `tool_result` can run for several calls at the same time. One that keeps state must keep it by the id of the call.
- den does not limit how many calls run at the same time, nor how deep they go. The extension must do that when a model chooses the calls.
- A tool that waits with `den.sleep` or `den.http` and does not ask `den.cancelled()` holds a cancelled turn until it returns, as before.
- The first prompt does not wait for servers whose tools are deferred.
- With `codemode`, the model needs at least one more reply before the first call of an MCP tool, for the lookup. For a server that it uses all the time, `"direct": true` in `mcp.json` puts the tools into the request.
- The log grows with each inner call, also when the model never sees its result.
- An older den ignores the new entries when it opens the session, so its transcript does not show them.

## Measured

A fake MCP server with 50 tools, 2027-01-02, Claude Code 2.1.358. The prompts are those of the 4-call session of [ADR 0003](0003-claude-code-relay.md), on `claude-haiku-4-5`. Each column has `cache_read` / `cache_write`:

| Call | Tools in the request | Tools deferred |
|---|---|---|
| 1 | 0 / 13,732 | 0 / 4,314 |
| 2 | 13,732 / 94 | 4,314 / 86 |
| 3 | 13,826 / 32 | 4,400 / 28 |
| 4 | 13,858 / 85 | 4,428 / 77 |

The first request is 9,418 tokens shorter, although it has the definition of `codemode`.

Then a server that connects only after the first request, and that the second command kills. Call 5 is a new den that goes on with the session:

| Call | Tools in the request | Tools deferred |
|---|---|---|
| 1 | 0 / 0 (too short for the cache) | 0 / 4,364 |
| 2, after the connect | 13,391 / 480 | 4,364 / 89 |
| 3, after the end of the server | 13,871 / 96 | 4,453 / 97 |
| 4 | 13,967 / 92 | 4,550 / 93 |
| 5, before the connect | 0 / 0 | 4,643 / 14 |

In call 2 of the left column, the cache most likely still had the 13,391 tokens from the first session. A sixth call, with a server that no longer starts, read 4,657 tokens and wrote 12. So no state of a deferred server costs the cache.

`claude-opus-5-6` solved four tasks with the same server, such as "What is the time zone and the team of the author of release 7?". It found the right tools with its first lookup each time. One such task wrote 17,795 tokens with the tools in the request and 1,959 with deferred tools, whose start was in the cache from an earlier task; that start is 5,352 tokens.
