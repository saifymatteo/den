# 0007: Host functions for skills, background jobs and images

Status: accepted (2026-12-27). [ADR 0038](0038-images-in-the-session-file.md) replaces where den keeps an image: in the session file, not in `<data dir>/images/`.

## Context

Matteo's pi logs show what den lacks in daily use: global instructions, skills, images, background commands, web tools, and prompts that reach the model during a turn. The core must stay a room (DESIGN.md, principle 1), so each of these belongs in an extension. Four things cannot be done in Lua with today's host functions:

- An extension cannot start a prompt. `/skill:name` and a finished background job both need it.
- A Lua task ends when its tool call returns, so nothing can watch a background process.
- An extension cannot list a directory without a shell, which differs per platform.
- Image bytes cannot cross into Lua: data crosses as JSON text, and each Lua state is limited to 64 MB.

## Decision

The core gains generic host functions. It knows nothing of skills, jobs or the clipboard.

- `den.prompt(text, {label})`, with the new capability `prompt`: sends a prompt as a client does. `label` is what clients show in place of a long text.
- **Steering:** a prompt that arrives during a turn joins it after the running tool calls. If the turn ends first, it starts the next turn. A prompt behind a queued command waits for that command. The loop owns this order, so no extension can supply it. Extensions see such a prompt through the `steer` event.
- `den.task(fn)`: runs a function on its own, after the caller returns.
- `den.proc.spawn({background = true})`: a cancel does not kill the process. Den still kills it at `/reload` and at exit.
- `den.fs.list(path)`: the entries of a directory.
- `den.fs.image(path)`: stores a copy of an image in `<data dir>/images/` and returns a reference `{id, media_type, bytes, width, height}` (`bytes` is the size). A tool result carries `images`, a list of references. The event log and the derived history hold references only.
- `den.http.open` replaces a JSON string `den-image:<id>` in a request body with the base64 bytes. A provider writes that marker where its API wants the data.

Images larger than 2000 pixels or 3.75 MB are scaled down, as in pi. The API refuses larger ones, and a refused image in the history would fail every later turn. The `image` package does this in Dart, because no tool for it exists on all three platforms.

## Why a capability for prompts

An extension that can prompt can make the model run any tool. Without its own capability, an extension with no rights could run commands through the model.

## Considered options

- **Steering as an extension.** This needs a hook that intercepts client prompts and another that edits the history between calls. That is more core code than the feature.
- **Base64 images in the history.** Simpler, but every request would copy every image through Lua. A few screenshots reach the memory limit.
- **Job output inside the notice.** The notice does not pass through `tool_result`, so `redact` would not mask it. The notice names the job, and the model reads the output with the tool.

## Consequences

- `context` reads instructions up to the filesystem root, as pi does. Whoever can write a parent directory can instruct the model.
- Two prompts sent in a row during a turn with tool calls now share one `turn_end`.
- The session files alone do not hold the images. A copied session needs `images/` too; a missing image becomes an error at the next request.
