# 0038: The session file holds its images

Status: accepted (2027-01-02). Replaces one point of [ADR 0007](0007-host-functions-for-daily-extensions.md): where den keeps an image.

## Context

ADR 0007 put the images that the model saw into `<data dir>/images/`, and only references into the event log. The directory looks like a cache. When the user deletes it, or copies a session file without it, each later request of that session fails. In pi, a session file is complete alone.

ADR 0007 had a good reason to keep the bytes apart: they must never pass through Lua, where a few screenshots reach the memory limit. That stays.

## Decision

- **An image is an entry of its own in the event log**: `image`, with `{id, media_type, bytes, data}`. `data` is the base64 text and `id` the hash of the content, as before. Tool results keep the short reference `{id, media_type, bytes}`.
- **The core writes it just before the tool result that names it**, once for each session. An image that no result names never enters the log. The result of an inner call ([ADR 0040](0040-an-extension-calls-a-tool.md)) does not count, because the model does not see it.
- **Image entries stand beside the branches.** Their `parent` is the entry before them, but no entry has an image as its parent. So `/tree` finds an image from any branch, and no compaction takes one away.
- **The data stays on disk.** den remembers only where the line of an image is. It reads the data when `den.http.open` replaces `den-image:<id>`, so the bytes never go through Lua, into a client message or into the derived history.
- **Until a result names it, an image is a temp file.** `den.fs.image` writes the scaled copy into a private temp directory, which den deletes at `/reload` and at its exit.
- **`/fork` copies the images that its branch names**, and no others.
- **An older session takes its images in when it goes on.** When den opens it, each image that a result of any branch names and the log lacks comes from `<data dir>/images/`. den writes nothing new to that directory. It does not delete it, because sessions that nobody opened still need it.
- **An image that is gone becomes a note for the model**, in the text of its tool result. The request does not fail.
- **The list of sessions skips images.** The fields before `data` have a fixed order, and `bytes` gives the length of `data`. So den jumps over an image and reads only its first bytes.
- **An extension reads a session file with `den.session.read(path)`**, which leaves the data of images empty. It needs `fs`, because it gives the text of a file at any path, so `fs:cwd` and `confine_files` must hold for it too.

## Considered options

- **The data inside the tool result.** The same image would be in the log more than once, and each part of den that handles a result would carry the bytes.
- **Image entries inside the branch, as all others.** An image that two branches use would be on only one of them. Compaction, `/fork`, the meter and the transcript would each have to leave it out.
- **A directory for each session.** The user can still delete or forget it.
- **Keep the data in memory.** Simpler, but a long session with screenshots would hold all of them.
- **Write the image when `den.fs.image` runs.** An extension can look at an image and not show it to the model.

## Consequences

- A session file grows by the size of its images plus a third.
- A program that reads a session file gets long lines. An extension that loads the whole file with `den.fs.read` can reach the memory limit, and `pcall` does not catch that.
- An older den ignores the image entries. It can go on with such a session only while `<data dir>/images/` has the images, so the first request after a downgrade can fail.
- The note changes an earlier message, so the first request after an image is gone writes the prompt cache again from there.

## Measured

A resumed session with an image still reads from the prompt cache. Measured on 2027-01-03 with the provider `claude-code` and the model `haiku`. Each prompt ran in a den of its own, and the second and third went on with `-c`:

| Call | `cache_read` | `cache_write` |
|---|---|---|
| 1: asks for the tool `read` | 0 | 8188 |
| 2: gets the image, and answers | 8188 | 187 |
| 3: after a resume, a question about the image | 8375 | 35 |
| 4: after another resume, asks for a text file | 8410 | 25 |
| 5: gets the text, and answers | 8435 | 77 |
