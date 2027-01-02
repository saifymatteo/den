# 0040: An extension calls a tool

Status: accepted (2027-01-02).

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

## Considered options

- **`den.call_tool(name, input)`, for any code.** A call from a command or a `stop` handler has no call in the transcript to stand under, and no turn that a cancel stops. Nothing needs it today. The function can come later, and `call.run` stays as it is.
- **The entry types `tool_call` and `tool_result` with a `parent`.** Each place that reads the log for the model would have to leave them out, and one that forgets it sends the wrong history and loses the prompt cache.
- **Only `call.run`, with `den.task` for calls at the same time.** It works, but each author would write the same loop that waits for the end of the tasks.
- **A rule in the core for tools that nobody may call**, such as `ask_user`. The extension that offers scripts knows which ones make no sense there.

## Consequences

- A handler of `tool_call` or `tool_result` can run for several calls at the same time. One that keeps state must keep it by the id of the call.
- den does not limit how many calls run at the same time, nor how deep they go. The extension must do that when a model chooses the calls.
- A tool that waits with `den.sleep` or `den.http` and does not ask `den.cancelled()` holds a cancelled turn until it returns, as before.
- The log grows with each inner call, also when the model never sees its result.
- An older den ignores the new entries when it opens the session, so its transcript does not show them.
