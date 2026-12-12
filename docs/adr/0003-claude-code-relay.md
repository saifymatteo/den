# 0003: `claude-code` relay, ported from pi-claude-code

Status: accepted (2026-12-12, parent [issue #27](https://github.com/saifymatteo/den/issues/27)). Supersedes the "no relay" and "no process reuse" parts of [ADR 0002](0002-claude-p-as-pure-model.md). The start flags, the zero-turn history replay, the inert SDK MCP server and the error handling of ADR 0002 stay.

## Context

ADR 0002 rejected the loopback relay of `earendil-works/pi-claude-code` as too much code for milestone 1. Since then, cost became the problem.

- Before [#26](https://github.com/saifymatteo/den/issues/26), a 10-call den run read only 5,497 cached tokens (system prompt and tools) on every call. `cache_write` grew to the full history on every call (5.9k to 37k). pi on the same subscription showed a growing `cache_read` and a small `cache_write`.
- The #26 fix marks the previous user stdin line for the cache. A 4-call haiku run then wrote 713, 3752, 3697 and 420 tokens, and read 4727 on call 4. Call 3 still missed (read 1352). The likely cause: Claude Code adds reminder text to the newest message, so the replayed copy differs next time.
- pi-claude-code fixes this class of problem in its relay. It is the most stable and the cheapest way that we know to use the subscription.

Decision of Matteo, 2026-12-12: den's `claude-code` provider follows pi-claude-code feature for feature. The relay lives in Lua, in the extension. The core gains only generic host functions.

## Decision

### Placement

- The core gains two generic host functions: a loopback HTTP server and a streaming HTTP client. Each one needs a capability. No Claude or Anthropic logic goes into the core.
- All Claude-specific logic stays in `extensions/claude-code/`: the relay, the request rewrite, the process pool and the billing guard.
- The core also gains an order-preserving JSON round trip in the prelude (see "JSON fidelity"). This is a fix to the existing `den.json`, not a new API.

### Relay flow

One provider call runs these steps:

1. The provider starts the relay once per `claude` worker: `den.http.serve` gives a URL `http://127.0.0.1:<port>/<random path>`.
2. The provider starts `claude -p` with the flags of ADR 0002 and `ANTHROPIC_BASE_URL=<relay url>`.
3. The provider writes the history as zero-turn stdin lines (ADR 0002). The last user line starts the one real request.
4. Claude Code sends `POST <relay url>/v1/messages`. The relay handler runs as its own task in the extension's Lua state.
5. The relay accepts one request per turn. A second request in the same turn (a native retry or a recovery attempt) gets HTTP 400 and is counted as denied.
6. The relay rewrites the JSON body: canonical user content from den's history, stable native system messages, cache breakpoints, tool schema and tool changes. Each step is its own ticket.
7. The relay sends the body to `https://api.anthropic.com/v1/messages` with `den.http.open`. Headers pass through, except the hop-by-hop list of pi-claude-code. `accept-encoding` becomes `identity`.
8. The relay streams each upstream chunk back to Claude Code. It also parses the SSE events itself and emits den provider events from them. The captured message is the source of truth: it keeps signed thinking, tool arguments, usage and the native stop reason, even when Claude Code later reports `error_max_turns`.
9. The provider reads stdout to the `result`, then checks the relay state: status 200, a complete capture, no stream error. Otherwise it raises an error that names the cause (upstream 5xx, stream cut before `message_stop`, connection lost, incomplete response).

### New host functions

Data crosses Dart and Lua only as JSON strings (ADR 0001). So bodies and chunks are UTF-8 text. The core decodes upstream bytes with a streaming UTF-8 decoder, so a chunk never splits a character.

Streaming client, capability `http` (the existing one):

```lua
-- Opens a request and returns after the response headers arrive.
-- request = {method = "POST", url, headers = {}, body = string, timeout = ms}
-- Raises on a network failure or the timeout (default 30000, whole request).
local res = den.http.open(request)
res.status   -- number
res.headers  -- {name = value}, names in lower case
res:read()   -- next body chunk as a string; nil at the end. Raises on a network error.
res:close()  -- aborts the request and closes the socket. Safe to call twice.

den.http(request)  -- unchanged: den.http is a callable table.
```

Loopback server, capability `http.serve`:

```lua
-- Binds 127.0.0.1 on a free port. The core makes a random path prefix
-- (32 bytes from a secure random source, base64url).
local server = den.http.serve({ handler = function(req) ... end })
server.url   -- "http://127.0.0.1:<port>/<prefix>", no trailing slash
server:close()  -- stops listening and drops open connections. Safe to call twice.

-- The core calls handler(req) as a new task for each request under the prefix.
req.method   -- "POST"
req.path     -- path after the prefix, for example "/v1/messages"
req.query    -- raw query string without "?", or ""
req.headers  -- {name = value}, names in lower case
req.body     -- the whole request body as a string
req:respond({ status = 200, headers = {} })  -- sends the status line and headers
req:write(text)  -- sends one body chunk; waits for the socket to drain;
                 -- raises when the client disconnected
req:finish()     -- ends the response
```

- The core answers 404 itself for any path outside the prefix and for any request with an `Origin` header. These requests never reach Lua.
- If the handler returns without `req:finish()`, the core ends the response. If it returns or raises before `req:respond`, the core sends 500.
- A server lives until `server:close()` or the end of the core. It is not bound to a turn, so a warm worker can keep its relay.
- A cancel from the client closes the open server connections and the open `den.http.open` requests of the running turn, as it kills the turn's processes today.

### Process reuse

The rules of pi-claude-code (`src/claude-cli.ts:892-1109, 1284-1421`):

- Only an exact linear continuation reuses a warm worker. The worker keeps a hash of the history it has seen (the sent lines plus the reply). A request continues it only when its history minus the last user line has the same hash. Then the provider sends only the last user line.
- The fingerprint of the launch (command, cwd, env, model, system prompt, tools, extra body, upstream) must match. Any change starts a fresh worker.
- A reply with a `tool_use` block is never a stable tip. Claude Code already added its inert MCP result to its hidden history, and den appends the real result. The worker is closed, and the next call replays.
- Errors, cancels and branches close the worker.
- At most 2 workers are retained. A worker is never reused after 5 minutes from its start. Lua has no timers, so the provider checks the age at the start of each call and closes stale idle workers then; the core kills all workers when it ends. A busy worker is never killed for its age.
- A failed continuation that did not stream output and did not reach the upstream is retried once on a fresh worker. Nothing was shown or charged.
- The pool key is the session id from the `session_start` event. den runs one session per core, so in practice the pool holds the turn worker and, at most, one more.

### Security

- The server binds only to `127.0.0.1`. It never binds to another address, and the Lua API has no option for it.
- The URL path has a random 256-bit prefix. Other local processes cannot guess it. Requests with an `Origin` header are refused, so a web page cannot reach the relay.
- The upstream must be `https`, or `http` on a loopback host (for test fixtures). The URL must have no user, password, query or fragment.
- Auth headers (`authorization`, `x-api-key`, `anthropic-*`) pass through the relay in memory, for one request. The core and the extension never write them to the event log, a status item, an error message, stderr or a file. Error messages quote only the `error.message` of an upstream error body, cut to 500 characters.
- Claude Code keeps its own credentials. den does not read Claude Code's credential files and does not refresh its tokens.
- The billing guard of ADR 0002 stays and grows (see the tickets): `ANTHROPIC_FOUNDRY_API_KEY` joins the refused variables, and an upstream message that asks for usage credits becomes a billing error. `DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS=1` allows overage, as `PI_CLAUDE_CODE_ALLOW_USAGE_CREDITS` does in pi.

### JSON fidelity

The relay decodes and re-encodes the request body in Lua. The current prelude loses information that the prompt cache depends on:

- Lua tables have no key order. `pairs` order depends on the hash seed of each Lua state, so a tool input or a schema can encode with another key order on the next call. Other bytes mean other tokens, and the cached prefix breaks.
- An empty array decodes to `{}` and encodes as an object. The API rejects `"content": {}`.
- JSON `null` decodes to `nil`, so the key disappears.

The prelude therefore gets an order-preserving decode and encode: a decoded object remembers its key order, a decoded array stays an array even when empty, and `null` stays `den.json.null`. An encode of a decoded value gives the same bytes except for whitespace. The same loss can already affect the #26 replay of tool inputs.

### Licence

pi-claude-code is MIT, Copyright (c) 2026 Armin Ronacher. The port follows the licence:

- Each ported Lua file starts with the line `-- Ported from earendil-works/pi-claude-code. Copyright (c) 2026 Armin Ronacher. MIT licence: see THIRD_PARTY.md.`
- `THIRD_PARTY.md` at the repository root holds the full MIT text of pi-claude-code. The first ticket that ports code adds it.
- Each ticket names the pi-claude-code file and lines it ports, so a reviewer can compare.

## What fixture tests can and cannot prove

The fake `claude` of `test/support/fake_claude.dart` grows: it sends a recorded Messages request body to `ANTHROPIC_BASE_URL`, like the real CLI. A fake upstream (a Dart `HttpServer` on loopback, given to the provider through `DEN_CLAUDE_UPSTREAM`) records the forwarded request and replays a recorded SSE stream.

Fixture tests can prove:

- The relay forwards exactly one request per turn and denies the second.
- The rewrite is deterministic: the forwarded body matches an expected file byte for byte, and two runs give the same bytes.
- Breakpoints sit where the rules say, and there are at most 4.
- Injected reminders are removed, and a history that does not line up fails the turn.
- Process reuse sends only the last line on a continuation, and replays after a branch, a tool call, a change or an expiry.
- Auth headers reach the upstream and appear in no log, status or error.
- Errors and billing stops map to the right messages.

Fixture tests cannot prove:

- That Anthropic's cache actually hits. Only a live run shows `cache_read` and `cache_write`.
- That a new Claude Code release still sends the same request shape, still honours `ANTHROPIC_BASE_URL`, or still adds the same reminders. Recorded fixtures freeze one version.
- That Anthropic accepts the rewritten request (beta headers, tool changes, thinking signatures) or bills it to the plan.

So every ticket that changes the request also needs one live cost run.

## How cost is measured

One fixed 4-call session, run before and after each ticket, on the same machine and Claude Code version:

1. Make a temporary directory with `notes.txt` that holds 3 lines of text.
2. Run `den --provider claude-code --model haiku --meter -p "Read notes.txt and tell me its first word."` in it. This makes 2 calls: a tool call, then the answer.
3. Run `den --provider claude-code --model haiku --meter -c -p "Read notes.txt again and tell me its last word."`. This makes 2 more calls.
4. Sum `cache_read` and `cache_write` over the 4 `assistant` entries of the session log, and list them per call.

Record the per-call values and the totals in the closing comment of the ticket, beside the values before the ticket. The first relay ticket records the baseline (the #26 state). A ticket that changes the request must not raise the `cache_write` total. The goal is the pi shape: `cache_write` near the size of the new content on each call, and a `cache_read` that grows.

## Consequences

- The `claude-code` extension needs the capabilities `env`, `fs`, `proc`, `http` and `http.serve`.
- `extensions/claude-code/init.lua` grows to several hundred lines. Lua extensions have no `require` today, so it stays one file unless a later ADR adds modules.
- The extension must handle the Lua limits of ADR 0001: 64 MB of memory and an instruction budget for each resume. A 1M-token request is about 4 MB of JSON. Its decode, rewrite and encode in pure Lua must fit both limits. The breakpoint ticket measures this with a 4 MB fixture.
- Process reuse keeps up to 2 `claude` processes alive between turns, for at most 5 minutes each.
- When Claude Code changes its request shape, the relay fails the turn with a clear error instead of sending a guess. The fix is a new fixture and a rewrite change.
