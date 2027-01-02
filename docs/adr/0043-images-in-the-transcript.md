# 0043: An extension shows an image in the transcript

Status: accepted (2027-01-02).

## Context

The agent makes screenshots and charts, and the user has to open each file. pi has the tool `present`, which shows an image in the conversation. pi cuts it into strips, and they cover the input line while they scroll.

A prototype ([#179](https://github.com/saifymatteo/den/issues/179)) tried five ways in Ghostty 1.4.0. Only the Unicode placeholders of the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/#unicode-placeholders) scroll, are cut at the edges, stay under menus and leave nothing behind. Matteo tried it and chose them.

## Decision

- **`den.ui.image(path, text)` shows a file** at the place of the call. It is a function and no field of a tool result, so a command, a task and an inner call ([ADR 0040](0040-an-extension-calls-a-tool.md)) can use it too.
- **The session file and the clients get the path and not the image**: the entry and the message `shown_image`, `{from, path, text, width, height}`. The model gets nothing. `text` is always there, as in the preview of a form ([ADR 0039](0039-forms.md)), for a client without images.
- **The core decodes the file once.** So the model hears of a broken file, and the client knows the size. The TUI keeps the rows free before it has read the file, and the transcript does not jump.
- **The capability is `fs`**, because the function reads a file and tells whether it is there. With `fs:cwd`, the file must be in the working directory.
- **The TUI draws placeholders.** It sends a PNG once. Then each cell is a sign that names its row and column of the image, so Nocterm handles it as text. Large images are scaled down first, and a GIF shows its first frame.
- **Elsewhere the path is a link (OSC 8)** that opens the file. It stands over each image too. When the file is gone, the reason follows the path. An editor ([ADR 0042](0042-den-in-an-editor.md)) gets the text and the path as a paragraph of the reply.
- **den asks the terminal in two steps.** First it asks only for the name (`CSI > q`). It sends a graphics command only to a terminal that answers, because Terminal.app shows each such command as text and does not tell its name. Ghostty does not know the question for placeholders, so its name counts, as that of kitty from 0.28.
- **tmux tells its own name.** Then den asks again through tmux, which needs `allow-passthrough on`.
- **den deletes its images** at the exit and when another session opens. Nobody else does that for placeholders.

## Rejected options

- **Strips, the `Image` of Nocterm, half blocks.** Strips and `Image` cover the input line, and text in half blocks is unreadable.
- **The image in the session file**, as those that the model saw ([ADR 0038](0038-images-in-the-session-file.md)). The model never needs it again, and a few screenshots would make the file many megabytes larger.
- **A list of terminals by environment variables.** They do not survive SSH, and inside tmux they can name the wrong terminal.
- **One graphics question for all terminals**, as the protocol proposes. Terminal.app shows it.
- **The size of a cell from the system (`ioctl`).** `CSI 16 t` needs no native code, and tmux answers it.

## Consequences

- When the file changes, the user sees the new image. When it goes, the image goes.
- An image has at most 297 rows and columns: the protocol has no more marks.
- A terminal draws an image in one size for each id. So a part of the screen that shows the same file in another size needs its own `place` in `ImageView`.
- With `allow-passthrough on`, tmux drops what den sends while its window is hidden. Such an image stays empty, and its link works. `allow-passthrough all` avoids this.
- After a crash or `kill -9`, the terminal keeps the images until it needs the memory. They do not show.
- den does not ask on Windows, where no terminal draws placeholders.
