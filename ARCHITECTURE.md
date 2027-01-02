# Architecture

This file is a map of the code as it is today. It does not describe plans. For the reasons behind the design, read [DESIGN.md](DESIGN.md). For single decisions, read the ADRs in [docs/adr/](docs/adr/).

## Overview

```
 bin/den.dart ─► lib/src/cli.dart
                   │  TUI client (lib/src/tui/tui.dart)  or  headless client (-p)  or  den acp
                   ▼
           client protocol (lib/src/core/protocol.dart):
           Core.send(map) / Core.messages (stream of maps)
                   │
                   ▼
 ┌──────────────── core (lib/src/core/) ─────────────────────────────┐
 │ agent loop · event log · derived history · meter · compaction     │
 │ registry (tools, providers, hooks, commands)                      │
 │ capability gate ─► host functions: fs, env, proc, http, http.serve│
 └───────────────────────────────┬───────────────────────────────────┘
                                 │ JSON strings over FFI
                                 ▼
 Lua host (lib/src/lua/host.dart + native/den_shim.c)
   one Lua state per extension · prelude.lua runs first in each state
                                 │
                                 ▼
 bundled extensions (extensions/<name>/)
   bash         tool: runs a shell command, streams output; background jobs
   read         tool: reads lines of a text file, or shows an image
   edit         tool: exact text replacement
   write        tool: creates or replaces a file
   context      before_turn: the date as a message; cwd, platform, global, parent and project AGENTS.md or CLAUDE.md
   skills       before_turn: the list of Agent Skills; a /skill:<name> command for each
   clipboard    Alt+V: puts the image on the clipboard into the prompt
   echo         provider: plays a scripted reply list (tests, smoke runs)
   claude-code  provider: `claude -p` through a loopback relay
   http-providers  providers: the endpoints of ~/.den/providers.json
   mcp          tools of the MCP servers in mcp.json
```

The other extensions of den are in the collection [den-extensions](https://github.com/saifymatteo/den-extensions) ([ADR 0022](docs/adr/0022-den-extensions-repository.md)).

**Notice about moved extensions.** Before the core starts, `findMoved` looks at the data dir once and sets `moved` in `settings.json`. When an older den has sessions there, it adds the moved extensions that were on by default to `enabled`, where those that the user turned on are already. `findExtensions` lists each moved name in `enabled` as an extension with a problem, until the user installs it or turns it off in `/extensions`. The TUI shows the install command at each start until then, and `den -p` prints it in one line on stderr. A new data dir gets no notice.

**Load order.** `findExtensions` in [extensions.dart](lib/src/core/extensions.dart) gives it: bundled, installed (`den install`, or an entry that the user wrote), local (a directory in `<data dir>/extensions`, [ADR 0028](docs/adr/0028-extensions-without-an-install.md)), then each `--extension <dir>`.

- **Same name:** of two installed or two local ones, the first one loads and the other gives a warning. An installed one wins over a local one. Else a later one replaces an earlier one.
- **Turned off:** an extension does not load when its name is in `disabled` of `<data dir>/settings.json` or in `--disable <name>` (repeatable; `CoreOptions.disabled`). One from `--extension` loads all the same ([ADR 0008](docs/adr/0008-extension-settings-and-installs.md)). An unknown name in `--disable` stops the start, but one of `movedExtensions` does not: old resume commands and `session-rename` name them.
- **Missing:** an installed one without its files gives a warning, and a bundled one of its name loads instead. `_localExtensions` leaves out the checkouts of `den install`.
- **Broken:** at the start, one that is not bundled and whose Lua code fails to load is skipped with a warning, and nothing that it registered stays. A bundled one that fails stops the start, and so does a directory of `--extension` that den cannot read.

## Files

| Path | Role |
|---|---|
| [bin/den.dart](bin/den.dart) | Entry point. Calls `runCli`. |
| [lib/den.dart](lib/den.dart) | What den exports, for its own tests and for those of den-extensions. |
| [lib/src/cli.dart](lib/src/cli.dart) | Parses flags. Starts the core, then the TUI or the headless client. For `den acp`, each chat starts its core. |
| [lib/src/acp/server.dart](lib/src/acp/server.dart) | `den acp`: the methods of ACP that den answers, and the open chats. |
| [lib/src/acp/chat.dart](lib/src/acp/chat.dart) | One chat of the editor, a client of its own core. Turns core messages into updates of ACP. |
| [lib/src/acp/tool_calls.dart](lib/src/acp/tool_calls.dart) | The tool calls of a chat in ACP: titles, kinds, files, diffs, output and images. |
| [lib/src/acp/chat_options.dart](lib/src/acp/chat_options.dart) | The model and the thinking level of a chat, as options of ACP. |
| [lib/src/acp/rpc.dart](lib/src/acp/rpc.dart) | JSON-RPC over lines: reads requests, sends answers, errors and notifications. |
| [lib/src/extension_commands.dart](lib/src/extension_commands.dart) | `den list`, `install`, `remove` and `update` of extensions. A git source is fetched to `<data dir>/extensions/.new-*`, checked, then renamed to `<data dir>/extensions/collection@<hash of the source>`, which all extensions of the source share. The rename and the write of `settings.json` succeed together, or the old files come back. A checkout goes when no installed extension uses it. |
| [lib/src/new_extension.dart](lib/src/new_extension.dart) | `den new`: writes a new extension from a template, and the types for editors. It never changes a file that exists. The guide shows the same files, and a test compares them. |
| [lib/src/extension_tests.dart](lib/src/extension_tests.dart) | `den test`: runs the Lua tests of an extension, each beside a core of its own. See "Tests of extensions". |
| [lib/src/list_text.dart](lib/src/list_text.dart) | The list of a command as plain text, for `den -p`. |
| [lib/src/moved.dart](lib/src/moved.dart) | The notice about the extensions that left the binary (ADR 0022). |
| [lib/src/signals.dart](lib/src/signals.dart) | The signals that end den. |
| [lib/src/release_notes.dart](lib/src/release_notes.dart) | The changelogs of den and of extensions that are not bundled: what is new since the versions in `<data dir>/changelog.json`, and `/changelog` ([ADR 0020](docs/adr/0020-changelogs.md)). Only the TUI uses it. |
| [lib/src/update.dart](lib/src/update.dart) | `den update`: finds the latest release and runs its `install.sh` or `install.ps1` on the installed directory. `tool/package.sh` writes the version to `den-version` there; a build that is not a release does not update. |
| [lib/src/tui/tui.dart](lib/src/tui/tui.dart) | Terminal client (Nocterm). Knows the core only through the client protocol. Holds the parts below, gives each its messages and keys, and lays out the screen. |
| [lib/src/tui/transcript.dart](lib/src/tui/transcript.dart) | What the conversation shows: the blocks, the prompts that wait, and whether work runs. Follows the messages of the core and draws nothing. |
| [lib/src/tui/block_view.dart](lib/src/tui/block_view.dart) | Draws one block of the transcript. |
| [lib/src/tui/file_query.dart](lib/src/tui/file_query.dart) | The `@file` that the user types: which paths match it, in which order. Pure. |
| [lib/src/tui/command_query.dart](lib/src/tui/command_query.dart) | What the user types after the name of a command: the subcommands and values that fit. Pure. |
| [lib/src/tui/prompt_editor.dart](lib/src/tui/prompt_editor.dart) | The input: editor keys, the prompts sent before, and the completion popup. |
| [lib/src/tui/menus.dart](lib/src/tui/menus.dart) | The commands that open a menu, such as `/model` and `/settings`: `run` starts one, `receive` opens it when the core answers, `current` is the open one. |
| [lib/src/tui/form_view.dart](lib/src/tui/form_view.dart) | Draws a form in place of the input, and takes its keys: a page for each question, then the review. `DenTui` holds the open forms and shows the oldest one. |
| [lib/src/tui/preview_view.dart](lib/src/tui/preview_view.dart) | The preview of the marked option of a form, and its place beside or below the options. |
| [lib/src/tui/form_answer.dart](lib/src/tui/form_answer.dart) | What the user has answered so far to one question of a form, and its fields in `form_answer`. |
| [lib/src/tui/session_tree.dart](lib/src/tui/session_tree.dart) | The sessions of `/resume` as the rows of a tree. Pure function. |
| [lib/src/tui/tree.dart](lib/src/tui/tree.dart) | The entries of `/tree` as rows, and its filters. Pure function. |
| [lib/src/tui/status.dart](lib/src/tui/status.dart) | The status items of the extensions. |
| [lib/src/tui/items.dart](lib/src/tui/items.dart) | The items of the screen: those of den, the widgets and the status items, in the order of the user. Pure functions. |
| [lib/src/tui/look.dart](lib/src/tui/look.dart) | The sections of `den.ui.style`. |
| [lib/src/tui/link.dart](lib/src/tui/link.dart) | Links that the terminal opens (OSC 8). Nocterm has none, so the target travels in the color of the text (`LinkColor`), and the backend ends each link (`closeLinks`). `opensLinks` tells which terminals need no URL on the screen. |
| [lib/src/tui/image_view.dart](lib/src/tui/image_view.dart) | Shows an image file: its path as a link, and the image where the terminal draws it. Each part of the screen can use it. |
| [lib/src/tui/terminal_images.dart](lib/src/tui/terminal_images.dart) | What the terminal can draw and which images it has. See "Images on the screen". |
| [lib/src/tui/placeholder_marks.dart](lib/src/tui/placeholder_marks.dart) | The marks for the rows and columns of a placeholder. |
| [lib/src/tui/picture.dart](lib/src/tui/picture.dart) | Reads an image file as the PNG for the terminal, in an isolate, and keeps the last ones. |
| [lib/src/tui/theme.dart](lib/src/tui/theme.dart) | The themes: the built-in ones, the files of the user in `themes/`, and `Palette.of`, which gives a component its colors. |
| [lib/src/tui/format.dart](lib/src/tui/format.dart) | Short texts for token counts, tool groups and call arguments, with the facts about the tools. |
| [lib/src/tui/picker.dart](lib/src/tui/picker.dart) | Picker: a filtered list of items to choose one from. Every menu uses it. A `PickerItem` has a label, which can have parts in their own colors, a detail, and a group, whose heading stands over its items until a filter is typed. |
| [lib/src/tui/widgets.dart](lib/src/tui/widgets.dart) | Holds the widgets of extensions and the places of all items, and draws the items: the sidebar, the panel, and the line under the input. |
| [lib/src/tui/line.dart](lib/src/tui/line.dart) | One line of a fixed width from colored parts, cut and aligned by the width on the screen. |
| [lib/src/tui/prompt_history.dart](lib/src/tui/prompt_history.dart) | The prompts and commands sent before: `<data-dir>/history/<key>.jsonl` per working directory, one JSON string per line. The key is a 64-bit FNV-1a hash of the absolute path (on Windows with `/` and in lower case). TUI state, not part of the event log. |
| [lib/src/tui/prompt_draft.dart](lib/src/tui/prompt_draft.dart) | The unsent prompt on disk. See "State of the TUI". |
| [lib/src/tui/markdown.dart](lib/src/tui/markdown.dart) | Markdown of replies and of messages of extensions, on the `markdown` package. `splitBlocks` finds the source of each block, for the copy buttons. |
| [lib/src/tui/source_text.dart](lib/src/tui/source_text.dart) | A file in the colors of its language, on the `val_highlight` package. It keeps each sign and line. |
| [lib/src/tui/long_column.dart](lib/src/tui/long_column.dart) | A column that draws only the rows on the screen, so long output stays fast. |
| [lib/src/tui/transcript_scroll.dart](lib/src/tui/transcript_scroll.dart) | Scrolls the transcript, also from prompt to prompt. |
| [lib/src/tui/table.dart](lib/src/tui/table.dart) | A table in a grid, whose cells wrap on a narrow screen. |
| [lib/src/tui/band.dart](lib/src/tui/band.dart) | The tinted band with a bar, for prompts, messages of extensions, tool groups and compactions. |
| [lib/src/tui/keymap.dart](lib/src/tui/keymap.dart) | The actions with their default keys, and `keybindings.json`, which `/keys` writes and `/reload` reads again. TUI state, not core state. |
| [lib/src/tui/copy_button.dart](lib/src/tui/copy_button.dart) | The copy buttons in their line, and the line above a code block. |
| [lib/src/tui/copy_cell.dart](lib/src/tui/copy_cell.dart) | A part of the transcript that shows its copy buttons under the mouse. |
| [lib/src/tui/scroll_thumb.dart](lib/src/tui/scroll_thumb.dart) | The thumb at the right edge of the transcript, the sidebar and the panel. |
| [lib/src/tui/motion.dart](lib/src/tui/motion.dart) | The option `motion`, and the parts that draw themselves again: `Live` while work runs, `Slide` for a bar. Each has its own state, so a frame does not rebuild the transcript, and no timer is left at rest. |
| [lib/src/tui/room.dart](lib/src/tui/room.dart) | The picture of the room in the sidebar, in half blocks. |
| [lib/src/tui/glow_rule.dart](lib/src/tui/glow_rule.dart) | The rule above the input: the words and the time of a turn, the text of a `work` message, the light, and how the last turn ended. The time comes from the clock `now` of `DenTui`, so a test sets it. |
| [lib/src/tui/copy_area.dart](lib/src/tui/copy_area.dart) | Reads the text that a mouse drag or a double click selects, in the transcript or in one other part of the screen (sidebar, popup, line under the input); the TUI copies it through OSC 52. |
| [lib/src/tui/backend.dart](lib/src/tui/backend.dart) | Nocterm stdio backend for the TUI. Workarounds for keys, pastes, the mouse wheel and frames that Nocterm or the terminal driver gets wrong go here; the comments in the file give the reason of each. It restores the saved tty settings on exit. |
| [lib/src/tui/program_status.dart](lib/src/tui/program_status.dart) | Window title, state (OSC 7501) and resume command (OSC 7577) for the terminal. See "Program status". |
| [lib/src/core/core.dart](lib/src/core/core.dart) | Agent loop, sessions, choice of the model, and the host functions that need a running core. |
| [lib/src/core/protocol.dart](lib/src/core/protocol.dart) | The client protocol: every message in both directions with its fields, and the checks. The core checks what a client sends: a wrong field gives an `error` that names it. The test harness checks what the core sends. Pure functions. |
| [lib/src/core/core_options.dart](lib/src/core/core_options.dart) | How den was started: flags, directories, environment, and whether someone drives the session (`interactive`) and den owns the terminal (`terminal`). |
| [lib/src/core/dotenv.dart](lib/src/core/dotenv.dart) | Reads `<data dir>/.env`. A variable of the real environment wins. |
| [lib/src/core/extension_set.dart](lib/src/core/extension_set.dart) | One loaded set of extensions with its processes, streams and temp files; calls the gate and then the host function. `/reload` replaces it. |
| [lib/src/core/host_functions.dart](lib/src/core/host_functions.dart) | The table of the host functions: capability, whether each works while an extension loads, and what serves it. |
| [lib/src/core/capabilities.dart](lib/src/core/capabilities.dart) | The capability gate before each host function. |
| [lib/src/core/hooks.dart](lib/src/core/hooks.dart) | The events of `den.on`, each with the rule that combines the answers of its handlers, and the one loop that calls handlers. |
| [lib/src/core/tool_calls.dart](lib/src/core/tool_calls.dart) | The tool calls that run now, and the inner calls that they make. See "Inner calls". |
| [lib/src/core/tool_facts.dart](lib/src/core/tool_facts.dart) | Checks the facts in `den.tool`, such as the words and the subject. See "Facts about tools". Pure functions. |
| [lib/src/core/files.dart](lib/src/core/files.dart) | `den.fs.read`, `write`, `list` and `temp`, and `den.session.read`. |
| [lib/src/core/extension_ui.dart](lib/src/core/extension_ui.dart) | `den.ui`: checks and keeps the status items, the look, the widgets and what the extensions loaded, and sends each change but the last. |
| [lib/src/core/colors.dart](lib/src/core/colors.dart) | The color names that an extension can use, and the check of a color. |
| [lib/src/core/preferences.dart](lib/src/core/preferences.dart) | Answers `/extensions`, `/settings` and `/widgets`: reads and saves the choices of the user. |
| [lib/src/core/session_views.dart](lib/src/core/session_views.dart) | What `/tree` and `/context` show, and the sizes of a compaction. Pure functions. |
| [lib/src/core/git.dart](lib/src/core/git.dart) | The branch of the working directory, without a git binary. |
| [lib/src/core/file_list.dart](lib/src/core/file_list.dart) | The paths under the working directory, for the popup of `@`. |
| [lib/src/core/extensions.dart](lib/src/core/extensions.dart) | Manifests, extension sources, registry. |
| [lib/src/core/commands.dart](lib/src/core/commands.dart) | A command of den or of an extension: what it accepts, how to read what the user typed, and the error for the rest. The core and the TUI share it. Pure functions. |
| [lib/src/core/extension_command.dart](lib/src/core/extension_command.dart) | Checks what an extension declared with `den.command`, and calls its functions. |
| [lib/src/core/given.dart](lib/src/core/given.dart) | Checks of the values that an extension gave: a table with known names, a list, a text of one line, a function. Pure functions. |
| [lib/src/core/control_characters.dart](lib/src/core/control_characters.dart) | Takes the control characters out of text from outside, before a terminal shows it. Pure functions. |
| [lib/src/core/modules.dart](lib/src/core/modules.dart) | Reads the Lua modules of a directory, for den and for `tool/bundle.dart`, and the test files for `den test`. |
| [lib/src/core/collection.dart](lib/src/core/collection.dart) | Reads and checks `collection.json`, and finds the collection of an extension. |
| [lib/src/core/sources.dart](lib/src/core/sources.dart) | The items of `extensions` in `settings.json`: `<path>`, or `<git source>@<ref>:<directory>`. Pure functions. |
| [lib/src/core/settings.dart](lib/src/core/settings.dart) | `<data dir>/settings.json`: the options of `/settings`, disabled and installed extensions. `<data dir>/auth.json` (mode 600): the options of type `secret`, `{extension: {key: value}}`. A write keeps unknown keys and a linked file. |
| [lib/src/core/widgets.dart](lib/src/core/widgets.dart) | Checks the tables of `den.ui.widget`; the places of the widgets in `settings.json`. |
| [lib/src/core/command_list.dart](lib/src/core/command_list.dart) | Checks the list that a command returned, and runs its actions. |
| [lib/src/core/command_lists.dart](lib/src/core/command_lists.dart) | Runs the commands of extensions and keeps the last list of each: serves the messages `list` and `action`, and sends `list_changed`. |
| [lib/src/core/forms.dart](lib/src/core/forms.dart) | The open forms of `den.ui.form`: checks each form and its answer, and closes them. See "Forms". |
| [lib/src/core/event_log.dart](lib/src/core/event_log.dart) | Append-only JSONL event log. |
| [lib/src/core/session_store.dart](lib/src/core/session_store.dart) | `den.sessions`: the groups of sessions and their trash. See "The trash of sessions". |
| [lib/src/core/session_request.dart](lib/src/core/session_request.dart) | `den.session.open`: reads and checks what the extension asks for. |
| [lib/src/core/log_lines.dart](lib/src/core/log_lines.dart) | Reads the lines of a session file, and jumps over the data of images. |
| [lib/src/core/session_lock.dart](lib/src/core/session_lock.dart) | The lock of a den on the session that it has open. |
| [lib/src/core/history.dart](lib/src/core/history.dart) | Derived history and compacted path. Pure functions. |
| [lib/src/core/meter.dart](lib/src/core/meter.dart) | Token meter. Pure function. |
| [lib/src/core/proc.dart](lib/src/core/proc.dart) | `den.proc`: processes, streamed output, tree kill. On Linux and macOS each process gets a session of its own (`den_own_session` in the shim), so an interactive shell cannot take the terminal from den; a program that asks for a password on the terminal, such as `sudo`, fails. `Processes.output` runs a program for den itself, such as `git` or `lsof`, so that it also ends with den and never gets `OSC7577_TOKEN`. |
| [lib/src/core/http.dart](lib/src/core/http.dart) | `den.http`, `den.http.open`, `den.http.serve`. |
| [lib/src/core/images.dart](lib/src/core/images.dart) | `den.fs.image`: the image store, scaling, and the bytes in request bodies. |
| [lib/src/core/image_file.dart](lib/src/core/image_file.dart) | Reads, checks and decodes an image file, for the core and the TUI. |
| [lib/src/core/shown_image.dart](lib/src/core/shown_image.dart) | `den.ui.image`: checks the file and gives the fields of `shown_image`. |
| [lib/src/core/confine.dart](lib/src/core/confine.dart) | Path helpers, and the path check for the `fs:cwd` capability. |
| [lib/src/lua/ffi.dart](lib/src/lua/ffi.dart) | FFI bindings to the shim and a few Lua stack calls. |
| [lib/src/lua/host.dart](lib/src/lua/host.dart) | One Lua state per extension; runs tasks as coroutines. |
| [lib/src/lua/prelude.lua](lib/src/lua/prelude.lua) | The `den` API, `den.json` and `require`. |
| [lib/src/lua/den/](lib/src/lua/den/) | The den modules, one file each: `den.paths` (the home directory, `~/.den` and `~/.agents`, and joining paths), `den.sse` (reads server-sent events), `den.frontmatter` (the fields at the top of a Markdown file), `den.text` (cuts text at a whole character), `den.mask` (hides given secrets in a text). |
| [lib/src/lua/test.lua](lib/src/lua/test.lua) | `den.test`: the functions of a test file. Only `den test` loads it. |
| [lib/src/lua/types/](lib/src/lua/types/) | The types of `den` and `den.test` for the Lua language server; den never runs them. The den modules are their own types. `editorTypes` in the bundle holds them. |
| [docs/extensions.md](docs/extensions.md) | The guide for extension authors. `test/guide_test.dart` runs its examples and compares it and the types with the code. |
| [native/den_shim.c](native/den_shim.c) | Sandbox in C: memory cap, instruction budget, safe libraries. |

## Life of one turn

[`Core._turn`](lib/src/core/core.dart) runs these steps. One turn runs at a time. A prompt that arrives during a turn joins it (step 9); see "Prompts and steering".

1. The client sends `{type: prompt, text}`.
2. The core appends a `user` entry to the event log and sends a `prompt` message.
3. The core fires `before_turn` with the prompt, the session name and the first prompt that the user typed in the session. Each string a handler returns joins the system prompt, and so does each text of `{parts = {{title, text}, …}}`. Each `{message = text}` becomes a `message` entry after the `user` entry; see "The system prompt and messages".
4. The core fires `before_reply`; each `{message = text, label = text}` becomes a `message` entry and a `prompt` message with `steered`, so the user sees it. Then it checks the meter. At the option `compact_at` (80 % of the context window by default) it compacts first (see step 11).
5. The core derives the history from the event log and calls the provider's `stream` handler. The request holds `system`, `messages`, `tools`, `purpose`, `model` and the thinking `level` (`off` to `xhigh`, default `medium`).
6. The provider emits `text`, `thinking`, `tool_call`, `usage` and `stop` events. The core sends deltas to the client. A `usage` event may name the `model` that answered; when the session has no model, the core pins that one after the `assistant` entry (a `model` entry and message), so the bar names it and the next start uses it. `claude-code` reports its default (`modelUsage`) and, for a pinned default, still launches without `--model`.
7. The core appends an `assistant` entry with text, thinking (when the reply had any), stop reason and usage. The derived history ignores the thinking and gives a tool call with no result (den stopped while it ran) an error result, because providers refuse an unanswered call; `/resume` shows it. It sends a `meter` message.
8. For each tool call, the core:
   1. appends a `tool_call` entry and fires `tool_call`. A `{block = reason}` answer stops the call; the first block wins.
   2. runs the tool, or makes an error result for a blocked or unknown tool. Each piece of output the tool streams (`call.output`) fires `tool_output` first: a string answer replaces the text, and an empty one sends nothing. Handlers of the tool's own extension do not run.
   3. fires `tool_result`. A table answer replaces the result; later handlers see the new one.
   4. appends a `tool_result` entry and sends it to the client.
9. If the reply had tool calls, the core adds the prompts that arrived meanwhile and goes back to step 4.
10. The core sends `turn_end`. Then it fires `stop` in the background, so slow work (memory retain) does not hold the next prompt. A failed turn fires `stop` too, with `error`.
11. Compaction ([`_compact`](lib/src/core/core.dart)) fires `before_compact` with the derived history. Without an answer, the provider summarizes everything before the last user prompt (`purpose: compact`, no tools). An answer can give the summary, name the first message to keep (also inside a turn, but never a result without its call), or postpone: not for `/compact`, nor at 95 % of the context window. Then the `compact` hook can replace the summary. The core appends one `compact` entry `{from, to, summary}`. The client message adds the used tokens `before` and `after`, and the `prompts` and `tool_calls` that the summary replaces. `compactionOf` derives these from the log, so the `transcript` of a resumed session has them too. The TUI shows them, and the summary on a click or Ctrl+O. With no new prompt to summarize, nothing happens. `/compact` runs the same code.

A `cancel` message kills the processes and closes the HTTP streams that the running turn started. A cancelled turn asks the provider no more and runs no further tool. The text that a reply had so far becomes an `assistant` entry (stop reason `cancelled`) without its thinking and tool calls, and a compaction that was running leaves no entry. The client gets the error `cancelled` and `turn_end`.

An `error` that ended a turn, also a cancelled one, has `ends_turn: true`, in the message and in the event log. Of the errors in a log, the TUI replays only these: the others were of a command or a handler. Logs from before this mark show none.

[`runHandlers`](lib/src/core/hooks.dart) calls the handlers of every event, one after another in load order. A handler error becomes an `error` message; the other handlers still run. A `tool_call` handler with `block_on_error` also stops the call then. The enum `Event` in the same file holds the rule of each event: collect (`before_turn`: texts and messages apart), messages (`before_reply`), texts (`deferred_tools`), first block wins (`tool_call`), first answer wins (`before_compact`), last text wins (`compact`), replace (`prompt`, `tool_output`, `tool_result`: the next handler gets the changed value), or no answer. A new event is one entry there.

## Inner calls

A tool calls other tools with `call.run` and `call.run_all` while it runs ([ADR 0040](docs/adr/0040-an-extension-calls-a-tool.md)).

- `Core._runTool` runs them too, so the handlers, `--tools` and a cancel count as for a call of the model. All calls of one `call.run_all` run at the same time. The id is that of the parent with a number, such as `c1.2`.
- Their entries are `inner_call` and `inner_result`: the data of `tool_call` and `tool_result`, with `parent`. Nothing that den derives for the model reads these types. The client messages are `tool_call` and `tool_result`, with `parent`.
- `RunningCalls` knows the call of each tool that runs. It refuses inner calls for one that is over, or of another extension. A call ends only after its inner calls, so these stand between its two entries.
- `Core._requestTools` leaves the deferred tools out of the request while an offered tool has `finds_deferred`. `/context` shows the same list. `Core._offeredTools` has all that can be called.
- `den.deferred_tools` runs the handlers of the event `deferred_tools` before it reads the list, so they can wait for a server.
- `den test` runs `test.tool` through `RunningCalls` too, so a tool can make inner calls there.

## Facts about tools

An extension says with `den.tool` how the calls of its tool show ([ADR 0045](docs/adr/0045-facts-about-a-tool.md)).

- `Tool.facts` holds them. `Tool.schema` (the request) and `Tool.info` (`den.tools()`) leave them out, so the model never gets them.
- The `session` message has the `tools`: all loaded ones by name, also those that `--tools` leaves out, because an old session can have their calls.
- `Preferences.toolFacts` puts the choice of the user, the option `top_level_tools`, over the `top_level` of the extension. Clients get only the result.
- `Registry.onToolsChanged` tells the core when a tool comes or goes, or when the user changes that option. The core waits for the end of the work at hand (`Timer.run`), then sends one `tools` message with all of them. `/reload` sends one too.
- `Transcript.toolFacts` has them in the TUI, and [format.dart](lib/src/tui/format.dart) reads them each time it draws a call. `ToolCall.isTopLevel` is the one place that says whether a call is at top level, and it asks them too. So a tool that comes later changes the calls that show already.
- The event log has no facts, so a resumed session shows those of the tools that are loaded now.

## The system prompt and messages

The system prompt stays the same bytes in a session, or the prompt cache is lost ([ADR 0024](docs/adr/0024-stable-system-prompt.md)). So text that changes goes into the conversation:

- A `message` entry `{extension, text}` is what a `before_turn` handler gave as `{message = text}`. It follows the `user` entry of its turn. One from `before_reply` can stand inside a turn.
- The derived history adds it to that user message as a block `{type: text, text, extension}`. After tool results, it begins a user message of its own. The same log gives the same bytes on each later call.
- The payload of `before_turn` has `sent`: the texts of the messages of this extension on the compacted path, so those that the model still has. `context` sends the date when it is not the last one there.
- Neither the `transcript` nor a client message has the entries of `before_turn`. Those of `before_reply` have a `label`, and clients show them. The meter counts both.
- A steered prompt gets none, because `before_turn` does not run for it.
- The tools stand before all that, so they go to the provider sorted by name (`Core._offeredTools`), not in the order in which they registered: MCP servers register theirs when they answer, which differs from start to start.
- [long_session.dart](test/support/long_session.dart) checks this for both providers over a resume, a new day, a `/reload`, a `/fork` and a `/compact`.

## Signals

- SIGTERM and SIGHUP (a closed terminal), and SIGINT in `den -p` and `den acp`, call `Core.terminate`. Windows has no SIGTERM. In the TUI, SIGINT stays Ctrl+C.
- `terminate` cancels the running turn, drops the prompts that wait, and waits up to 5 s for the turn and the `stop` handlers. Then it runs `shutdown` (up to 3 s) and kills every process. `den -p` prints no answer then, and exits with 128 plus the number of the signal. `den acp` exits with 0.
- A signal that den was started to ignore stays ignored, so `nohup den -p` survives a logout.
- After a hangup each write to the terminal fails. The TUI and `den acp` catch that error (`survivingClosedOutput`), because it would end den before the core closed.
- A signal while den still starts ends it at once.

## Prompts and steering

- A prompt comes from a client (`prompt` message) or from an extension (`den.prompt`). Its `user` entry is `{text, label, from}`: `label` is what clients show for a long text, `from` the extension. The derived history has only the text.
- `prompt` handlers run before a prompt enters the history, steered or not. A string they return is what the model gets; what was sent becomes the `label`.
- A prompt that arrives during a turn waits in `_waiting`. After the tool calls of a reply, `_steer` appends each one as a `user` entry and fires `steer`; `before_turn` does not run for it. Without a further tool call, it starts the next turn. After a cancel too.
- A prompt behind a queued command (`/new`, `/model`) never joins the running turn: it waits for the command. One with a `record` does join, because it belongs to this session.
- A prompt with `starts_turn = false` starts no turn. `_steer` takes it during a turn, and at the start of one, right after its prompt.
- `_dropUnrecorded` removes the prompts that wait and have a `record`, right before `session_start` and `branch`. So an extension that misses the record there can send the prompt again, and it never arrives twice.
- `notes` in the `user` entry names what extensions added, such as `skill grilling`: from `{text, note}` of a `prompt` handler, or `note` of `den.prompt`. `request` is the part of an extension's prompt that the user typed.
- The TUI shows a prompt of an extension, and each addition, as a closed block of its own (`▸ skill grilling`), not as a prompt of the user. A click or Ctrl+O shows the text.
- A prompt or a command that the core did not take yet shows above the input, under one title for each group: `queued, after this step` (the prompt joins the running turn) or `queued, after this turn`. The `prompt` message moves it to the transcript, to the place where the model got it. A queued `/compact` or `/reload` leaves it at its `work` message.
- `take_back` removes the newest prompt of a client from `_waiting`, also one behind a command. The core answers `taken_back` with its text, or with null when a turn took it first. Only that answer changes the TUI, so a prompt never both runs and returns to the input. Commands and prompts of extensions stay.
- The core sends a `prompt` message for each prompt that enters the history. A steered one has no `turn_end` of its own.
- `command_end` has `prompted: true` when the command sent a prompt, so `den -p "/skill:x"` waits for the turn. It has `failed: true` when the command failed. `den -p` exits with 1 for that and for a failed turn (`turn_end` without a text), not for another `error`, such as that of a handler.
- A prompt of an extension is dropped when den closes, when `/new` or `/resume` replaced its session, or when `/reload` replaced the extension.

## Keys of extensions

- `den.key(key, fn)` takes a letter or a digit with Ctrl, Alt or both. `{action, description}` names it for `/keys`. The `session` message has the `keys`; `/reload` sends a new `keys` message.
- [Keymap](lib/src/tui/keymap.dart) finds the action of a key press: first the keys of the user in `<data dir>/keybindings.json`, then the defaults of den, then those of the extensions. For an action of an extension the TUI sends `{type: key, key}` with the key that the extension registered. The core runs the handler at once, also during a turn.
- `den.ui.insert(text)` sends `insert`; the TUI puts the text into the input at the cursor. A headless client ignores it.

## Forms

[ADR 0039](docs/adr/0039-forms.md) has the reasons, and `protocol.dart` the fields of `form`, `form_answer` and `form_closed`.

- `CoreOptions.forms` says whether the client shows forms. The TUI does, `den -p` and `den acp` do not. It never changes while den runs.
- `den.ui.form` waits for the end of its form. A form that opens during a turn belongs to that turn (`Processes.turnOfCaller`), as a process does; that of a `stop` handler does not.
- den gives the extension a `reason` for each form that it closes (`FormClose`). A cancel that comes from the exit is `exit`, not `cancelled`, so an extension can show the form again in the next den.
- `Core._cancel` closes the forms of the turn. A `form_answer` with `cancel` calls it for the turn of the form.
- `Core._finishStops` closes all forms before it waits for the `stop` handlers, because one of these can wait for a form. `/new`, `/resume`, `/fork`, `/tree`, `/reload` and `den.session.open` call it. What opens after that closes right before `session_start` or `branch`. `/tree` calls it only after the model wrote the summary: when that fails, the user stays, and so do the forms.
- At the exit, a turn that waits for a form is cancelled, and a new form closes at once.
- A form in the background has no turn. `_whenFormEnds` gives its end to the function of the extension and puts that work into `_stops`, so a change of the session and the exit wait for it. Without that, the record of an answer could land in the next session.
- `CoreOptions.backgroundForms` says whether the client shows forms in the background. In the TUI, `DenTui` holds the answers so far (`FormAnswer`), so a form that the user sets aside keeps them.
- The `session` message has the open `forms`, so a client that joins can show them.
- `checkForm` sends the image of each preview through the gate of the file functions (`ExtensionSet.fileOf`), and does not look at the file. `OptionPreview` of the TUI does.
- `PreviewPlace` has one size for all options of a question, and `_keyRows` keeps the same number of rows, so the form does not move with the mark. An image counts as a square one, because its size comes only after an isolate read it.
- `Forms.answer` looks at each image of an answer (`checkImage`) and refuses one that is gone or no image. The TUI keeps the form until `form_closed`, so the user can correct the answer.
- `insert` goes to the open text field of a form (`FormViewState.insert`), else to the input. The form keeps the path of each inserted image by its mark, and an answer has the images whose marks are still in its text.

## Images

- `den.fs.image(path)` keeps a copy in a private temp file and returns `{id, media_type, bytes, width, height}`; the id is `<sha256>.<ext>`. It scales down an image above 2000 pixels or 3.75 MB, in an isolate, and writes a cut JPEG anew. It refuses a file above 50 MB, and an image above 50 million pixels before it decodes it, because a small file can unpack to very many.
- A tool returns such references in `images`. The `tool_result` entry, the client message and the derived history hold `{id, media_type, bytes}` only; the meter counts 1600 tokens for each.
- Just before that `tool_result` entry, `Core._keepImages` writes an `image` entry `{id, media_type, bytes, data}` for each image that the log lacks ([ADR 0038](docs/adr/0038-images-in-the-session-file.md)). `EventLog.addImage` is the only writer. No entry has an `image` as its parent, and `EventLog.entries` and `path` leave them out.
- A session that goes on first takes the images that its results name, in any branch, from `<data-dir>/images/`, where an older den kept them. den only reads there.
- A `den-image:` marker needs an image in the log, so the derived history puts a note in the place of one that is gone. `deriveHistory` gets the ids in the log as `images`.
- `EventLog` knows only the place of each `image` line, and reads the data at a request. `/fork` copies the images that its branch names.
- [log_lines.dart](lib/src/core/log_lines.dart) reads every session file. It jumps over the data of an `image` line with its `bytes`, so the fields before `data` keep their order. `den.session.read` gives an extension the same lines as text, with `data` empty.
- A provider writes `den-image:<id>` where its API takes base64. `den.http.open` replaces the marker with the bytes, so they never enter a Lua state. The marker must be a whole JSON string or end a base64 data URL; in running text it stays text.
- `claude-code` sends Claude Code the text of such a result only; the relay puts the image into the request.
- `anthropic-messages` sends image blocks inside the tool result, except to a model whose `input` lists no `image`.
- `openai-completions` sends the images in a user message after the tool results, to models with `image` in `input` (or that the endpoint lists with vision). A model that gets no images gets a note.
- The derived history keeps at most 20 MB and 80 images, because an API refuses a larger request. Past that, all earlier images leave it at once, with a note; the event log keeps them.
- A `tool_result` handler that returns no `images` leaves those of the tool.

### Images on the screen

`den.ui.image` shows a file to the user ([ADR 0043](docs/adr/0043-images-in-the-transcript.md)). The entry and the message `shown_image` have its path, a text and its size. The derived history has nothing of it.

- `DenBackend` and `DenTui` share one `TerminalImages`. The backend gives it the input, and writes its commands with each frame. So an answer of the terminal never becomes a key.
- It asks at the start: the name, then graphics only when a name came. Until then, and without an answer, each image is a link.
- A cell of an image is U+10EEEE with three marks: the row, the column and the high 8 bits of the id. The low 8 bits are a color of the 256. Nocterm would change it into RGB, so the color is an object of its own (`_PlainColor`), as that of a link.
- The data of an image goes out before the frame, and its size inside the frame. A new size deletes the old one first.
- Past 60 million pixels, the images that were off the screen for the longest time leave the terminal. They come back when they show again.
- `clear` deletes all of them for another session, and the backend does it before it leaves the screen.

## Dart and Lua

- Data crosses the boundary only as JSON strings ([ADR 0001](docs/adr/0001-lua-extensions-gated-by-spike.md)).
- Each call into Lua is a task: a new coroutine that runs the function that [prelude.lua](lib/src/lua/prelude.lua) returns. The shim keeps it in the registry of the state.
- A host function yields `{op, args}` as JSON. [host.dart](lib/src/lua/host.dart) serves it, then resumes the coroutine with `{value}` or `{error}`.
- Lua never calls into Dart. Every shim call that can allocate runs inside `lua_pcall`, so a Lua error never unwinds through a Dart frame.
- The shim gives each state a 64 MB allocator cap and an instruction budget of 200 million per resume. The budget hook re-arms itself, so `pcall` cannot swallow it. Lua runs a hook with the hooks off, so `charge` turns them on again and takes away the message handler before it raises. Else the handler of `xpcall`, or a `__close` of a coroutine, would run without a budget. The main state has no hook, so no code of an extension runs there, and `setmetatable` refuses `__gc`, because Lua runs finalizers with the hooks off. The budget counts Lua instructions. A pattern can backtrack for minutes in one call of `string.find`, so the vendored `lstrlib.c` has the one change that den makes to Lua: each character that a pattern compares also counts (`den_charge`). Keep it when you update Lua.
- Safe libraries only: base, coroutine, table, string, math, utf8. `dofile` and `loadfile` are removed. `load` accepts text chunks only.
- **Modules** ([ADR 0021](docs/adr/0021-extension-modules-and-collections.md)): `require("text.cut")` runs `text/cut.lua` of the extension, once per Lua state.
  - [modules.dart](lib/src/core/modules.dart) reads all of its Lua files when den finds the extension, and their texts go into the state with the `load` message. So `require` never leaves Lua: it reads no file and needs no capability.
  - A module runs in the task that requires it, under the same limits, and it can call host functions. When another task needs it meanwhile, that one waits.
  - Names with a further dot (`.git`, `a.b.lua`), links to directories, links to files outside of the directory, and `test/` hold no modules.
  - The den modules (`den.<name>`, embedded in the binary) go into each state too; a file of an extension under `den/` never loads. A den module calls no host function that needs a capability while it loads.
- **Collections**: `collection.json` names the directories of its extensions.
  - Each name is a plain directory beside the file: no path, no link and not `lib`, because a collection comes from someone else. [collection.dart](lib/src/core/collection.dart) refuses all else with an error that names the file.
  - When den reads an extension, it looks for `collection.json` in the parent of its real directory. If that file names the extension, the modules in `lib/` go into its Lua state too; a module of the extension with the same name wins. Each extension gets its own copy, so no state is shared.
  - The root of a collection is never an extension itself.
- An extension error, a memory error or a budget error fails only that call. The other extensions keep working.

## Capabilities

Each extension declares capabilities in `extension.json`. The table `hostFunctions` in [host_functions.dart](lib/src/core/host_functions.dart) declares each host function once: its capability, whether it works while an extension loads, and what serves it. The gate in [capabilities.dart](lib/src/core/capabilities.dart) (`checkedCall`) reads it before each call. It refuses a function that the manifest does not grant, and one that the table does not declare. A new host function needs a line in the table and one in `test/host_functions_test.dart`. An extension whose manifest names a capability that den does not know does not load, wherever it comes from.

A function made with `HostFunction.ofCore` needs the running core, so it fails while an extension loads. That is why an extension calls `den.ui.style` in `session_start`, whose payload has `provider`, `model` and `level`.

The payload of `session_start` also says who uses den. `interactive`: someone drives the session, and den goes on after a turn, so background work makes sense. `terminal`: den owns the terminal, so an extension can claim it. Both are true in the TUI and false in `den -p`. `CoreOptions.terminal` follows `interactive` unless the client sets it; a client without a terminal sets it to false.

| Capability | Host functions |
|---|---|
| `fs` | `den.fs.read`, `den.fs.write`, `den.fs.list`, `den.fs.image`, `den.session.read`, `den.ui.image` (any path), the image of a preview in `den.ui.form`, `den.fs.temp` (a file in a temp directory that only the user can enter; den deletes it at `/reload` and at its exit, after it killed the processes) |
| `fs:cwd` | the same functions, only inside the working directory (symlinks resolved); `den.fs.temp` as with `fs` |
| `env` | `den.env` (the environment of den, plus `<data dir>/.env`; without a name, all of it as a table) |
| `proc` | `den.proc.spawn`, `den.proc.which`, process methods |
| `http` | `den.http`, `den.http.open` and its response methods |
| `http.serve` | `den.http.serve` and its request methods |
| `prompt` | `den.prompt` |
| `secrets` | `den.secrets` (the secrets of every extension; its own ones an extension gets from `den.setting`) |
| `session.open` | `den.session.open` (only in a command that the user runs) |
| `sessions` | `den.sessions.groups`, `trash`, `trashed`, `restore`, `delete` |
| `tools` | `call.run` and `call.run_all` of a running tool |
| none | `den.tool`, `den.remove_tool`, `den.tools`, `den.deferred_tools`, `den.cancelled`, `den.provider`, `den.on`, `den.command`, `den.key`, `den.ui.status`, `den.ui.style`, `den.ui.widget`, `den.ui.loaded`, `den.ui.list_changed`, `den.ui.insert`, `den.ui.form`, `den.ui.shows_forms`, `den.setting`, `den.platform`, `den.executable`, `den.cwd`, `den.date`, `den.now`, `den.sleep`, `den.record`, `den.name`, `den.session.history`, `den.task`, tool output, provider `emit` |

With the core option `confine_files` on (off by default), `fs` acts as `fs:cwd` for an extension with `"confinable": true` in its `extension.json`: `read`, `write` and `edit`. `bash` stays free, so this is no sandbox ([ADR 0015](docs/adr/0015-confine-file-tools.md)).

## Event log and sessions

[protocol.dart](lib/src/core/protocol.dart) has the fields of every message that this section names. The text here says what the fields do not.

### Files and entries

- `--session-dir` (`CoreOptions.sessionDir`) names the directory of the event logs; the default is `<data-dir>/sessions`. The sessions of subagents are in `sessions/agents`, those that `session-rename` starts in `sessions/session-rename`. `--continue` and the last model read only the files right in the session directory, so they never pick one of those.
- `--parent <session id>` (`CoreOptions.parent`, [ADR 0033](docs/adr/0033-the-tree-of-resume.md)) starts a subagent of that session: its `session_start` entry has the id as `subagent_of`, as that of a fork has `forked_from`. Without `--session-dir`, its session goes to `sessions/agents`. An id for `--resume` or `/resume` can be that of a session in either directory. A continued subagent is a normal session: no limit of its first run is in the log.
- **One den for each session** ([ADR 0041](docs/adr/0041-one-den-for-a-session.md)): an open `EventLog` holds a [SessionLock](lib/src/core/session_lock.dart), and `EventLog.open` refuses a session that is open in any den or in another core of this process. All sessions of a directory share `locks/sessions.lock` in it, one byte for each. Never open that file elsewhere, and never lock the log itself: on Linux and macOS a lock goes when the process closes any handle of the file, and on Windows others could not read the log.
- One session is one file: `<data-dir>/sessions/<UTC start time>-<random id>.jsonl`. The default data dir is `~/.den`.
- Each line is one entry: `{id, parent, type, ts, data}`. `ts` is UTC ISO 8601.
- Entry types: `session_start`, `user`, `assistant`, `tool_call`, `tool_result`, `inner_call`, `inner_result`, `compact`, `branch`, `error`, `name`, `model`, `record`, `message`, `image`, `shown_image`.
- **Records** ([ADR 0014](docs/adr/0014-records-of-extensions.md)): `den.record(data)` appends a `record` entry `{extension, data}`. The extension gets its own records of the active branch as `records` in `session_start` and `branch`. The derived history, the meter and the `transcript` leave them out. A prompt of an extension and a tool result can have a record in the field `record` of their own line (`recordOf`), so a crash never leaves one without the other. `claude-code` and `http-providers` keep there what the start of the next request depends on, so the prompt cache holds after a restart, `/reload`, `/fork` and `/tree`.
- The core appends and flushes each entry. It never rewrites the file. A cut line is skipped with a warning.
- Everything that the model gets, the meter and the transcript come from `EventLog.path`, the active branch. The name and the prompt list of `/resume` come from the whole file.
- [history.dart](lib/src/core/history.dart) derives the model history: the path from the root to the last entry, with each `compact` entry in place of its range. Compactions nest. It ignores `name`, `model`, `record`, `inner_call` and `inner_result` entries.

### The trash of sessions

[session_store.dart](lib/src/core/session_store.dart) serves `den.sessions` ([ADR 0044](docs/adr/0044-cleanup-of-sessions.md)). A change must keep these rules:

- A call holds the lock of the cleanup, and first ends what a crash stopped (`_recover`).
- A group moves through `trash/<time>-<id>.moving`, and the final name comes last. Only a directory with a final name is a group of the trash.
- Between the locks of a group and the last rename there is no `await`, so the exit of den cannot come in between.
- Nothing overwrites, copies, or deletes in `sessions`.
- `_openFiles` finds the dens without a lock. Its answer must name the lock file, which this den has open. Else it is not complete, and nothing moves.

### Models and the context window

- The `level` client message sets the thinking level from the next provider call. The core appends a `model` entry `{provider, model, level, context_window}` and sends a `model` client message. A resumed session continues on the provider, model and level of its last `model` entry. A provider that is not loaded gives a warning, and the chosen provider stays. `--model` keeps the chosen provider.
- A new session without `--provider` starts on the model that `/settings` names, else on the last model of the newest session in the session directory, any working directory ([`EventLog.lastModel`](lib/src/core/event_log.dart)). With neither, `den -p` ends with an error, and the TUI starts without a provider and points to `/model`. A new session on a known model appends a `model` entry at its start, so the next start finds it.
- The `models` client message asks for the models of every provider. The core answers `models` at once, and again after each provider answered: they all run at the same time. `loading` names those that did not answer yet, and the last message has none. A later message only adds models at the end, so the mark of an open menu stays. Once the user closed the menu, a late message does not open it again.
- A provider registers an optional `models` function. The core keeps its list until `/reload`, and asks again after a failure. A provider without a list shows once with model null.
- The `model` client message `{provider, model}` switches both from the next turn (model null: the provider's default). It also appends a `model` entry and sends a `model` client message. After each change of provider, model or level the core fires the `model` hooks with `{provider, model, level}`.
- The context window of the meter is the window of the current model: the model list gives it at a switch, a `usage` event with `context_window` replaces it, and else the provider's registered window holds. A window that a reply reports goes into a new `model` entry when it differs from the last one. A resumed session without a logged window asks the model list before its next prompt. A switch sends a `meter` message. When the history no longer fits the new window, the next turn compacts first (step 4 of "Life of one turn"). The derived history is neutral, so a switch needs no conversion (ADR 0005).
- [meter.dart](lib/src/core/meter.dart) takes the usage of the last reply and adds about one token per 4 characters for later entries. After a compaction it estimates the whole history, corrected by the last usage: the system prompt and the tools count, and code takes more tokens than plain text.

### Sessions

`/name`, `/new`, `/reload`, `/fork`, `/resume` and `/compact` are core commands.

- `/name <text>` appends a `name` entry and sends a `name` message. The latest entry wins. An extension names the session with `den.name(text, {session})`, but only while it has no name, and only when `session` is still the running one.
- `/new` closes the log and starts a new session in the same working directory: a new file, a `session_start` entry, the `session_start` hooks, then a new `session` message to the client.
- `den.session.open` ([ADR 0037](docs/adr/0037-open-a-session.md)) starts a session as `/new` does, from a command of an extension ([session_request.dart](lib/src/core/session_request.dart) reads what it asks for):
  - It works only while `_command` runs that command, because the queue then holds all other work. `Core._opener` stands for this time. The command waits for a call that a `den.task` of it left behind.
  - Every check comes before the new log: the model against the list of its provider, the level, the parent, and the command in the prompt. After it, the order is that of `/new`, with `opened_from` in `session_start` and the record before the hooks.
  - After `command_end`, the core starts the first prompt itself, in the same piece of queued work. So no prompt or `/new` that waits comes before it. For `/skill:<name>`, the core runs that command and takes the prompt that it sent out of `_waiting`.
  - The prompt has `from`, and a `request` equal to its text. Clients and `/tree` show such a prompt as one of the user (`isRequest`). The message of the extension is a `message` entry with a label, after those of `before_turn`.
- `/reload` loads every extension and `<data dir>/.env` again, and the session goes on (same log, model and level):
  - The core loads the new set (`ExtensionSet` in [extension_set.dart](lib/src/core/extension_set.dart)) before it stops the old one. A set that fails to load, or that lacks the current provider, is an `error`, and the old set stays.
  - Then the core waits for `stop` work, sends `reload`, fires `shutdown` on the old set, kills its processes, closes its servers and Lua states, removes all that it showed through `den.ui`, and fires `session_start` (`resumed: true`, with the history) on the new one.
  - The extensions lose what they kept in memory, but get their records back (see "Records"). So a reload, or an extension turned on or off, leaves the start of the request as it was, and the prompt cache holds.
  - A new tool is a `tool_addition` late in the request, but only for models with the tool changes beta. Elsewhere the tools stand before the conversation, and a change of them writes the whole context again. A tool whose definition changed has no such block and costs the cache once.
  - Bundled extensions come from the binary: to work on one, start den with `--extension extensions/<name>`.
- `/fork` copies the active branch into a new file, names it `<name> (fork)`, and goes on there. The copy has the records too, so the prompt cache of the old session serves the new one.
- The `tree` client message asks for the entries of all branches; the core answers `tree`, without the entries that no user cares for. With `go: <id>` it moves: a `branch` entry `{from, summary}` whose `parent` is the target becomes the last entry, so the log is still only appended to, and a resume finds the place. A prompt of the user moves to its parent and comes back as `draft`. With `summarize` the provider first sums up what is left, and the summary stands in the derived history as a user message. The `branch` event gives extensions the new history and their records there.
- `/resume <id>` opens session `<id>`, closes the log of the one before, continues on its last `model` entry, appends `session_start` (`resumed: true`) and fires the `session_start` hooks. Its `session` message (`Core.info`) also holds `transcript`: the entries of the log, which the TUI replays. A start with `--continue` or `--resume` gives the same. The id of the current session goes on in the same log. An unknown id, or a session that is open in another den, is an `error`; the session stays.
- The `sessions` client message asks for the sessions of the working directory. The core answers `sessions`, the one used last first, with the current session and the subagents. `kind` is `fork` or `subagent`, and `parent` the id of its original or of the session that started it, which can be missing in the list. A session that an extension opened has a `parent` and no `kind`. Both come from the last `session_start` entry that has one, because a fork copies the entries of its original. A subagent without a parent is left out. The label is the session name, else the first prompt; a session with neither is left out.
- `--resume <id|path>` opens a session; `--continue` opens the session of the working directory that was used last: the one with the latest prompt or name. One that was only opened does not count. Two paths are the same directory when their absolute forms are, on Windows without case (`isSameDirectory` in [confine.dart](lib/src/core/confine.dart)); symlinks are not resolved.

### An editor as the client

`den acp` ([ADR 0042](docs/adr/0042-den-in-an-editor.md)) serves an editor over stdin and stdout.

- Each `session/new` starts a core with `interactive: true` and `terminal: false`. `session/close` calls `Core.terminate`. So do the end of stdin, a signal and a closed stdout, for all chats.
- `Chat` handles the messages of its core from the start on, but sends updates only after the answer to `session/new`: the editor does not know the chat before.
- The end of den waits for chats that close, and at most 5 s for those that start.
- `Chat` knows which prompts a turn took: a `prompt` message without `from` stands for the oldest one that waits. One with `from` can be a prompt of the user that an extension took over: then its `label` is the text. `turn_end` answers only the prompts that were taken, because an extension can have started the turn.
- A turn that fails before its `prompt` message, as without a provider, answers the oldest prompt.
- `session/cancel` sends `take_back` for each prompt that waits, then `cancel`. So it also stops a prompt whose turn has not started.
- A `shown_image` becomes a paragraph of the reply with its text and its path (`shownImageLine`, as in `den -p`).
- `turn_end` has the `stop_reason` of the provider. `max_tokens` and `refusal` reach the editor.
- `ToolCalls` reads the file of `write` when the call starts, before the tool changes it: a diff without the old text means a new file, which an editor deletes to undo the call. A file above 1 MB, or one that is no text, shows no diff.
- A diff stays after the call, in place of its result. When the call fails or is blocked, the reason takes its place.
- The output of a running call goes out at most five times per second, with the last 10 KB of it, because each update replaces the one before. The result has all of it.
- Each new chat asks for `models` at once, and again after a reload. The answer to `session/new` waits up to 2 s for the lists of all providers, because Winc sets the model that it remembers only when that answer has it. `config_option_update` adds the models of a slower provider.
- The core changes the model and the level only after the running turn. `ChatOptions` shows a choice at once and keeps it until the core has it, so the panel never jumps back.
- Only `Rpc` writes to stdout, and `print` in Lua goes to stderr. An error that does not end a turn goes to stderr.

### What clients ask for

- **Start:** a client starts with the client message `{type: session}`; the TUI and `den -p` do so too. The core answers with the `session` message (`Core.info`), which it also sends when another session or branch opens. The answer always has the `transcript`, so a client can join a session at any time; the message that the core sends by itself after `/new` has none. The TUI ignores the `transcript` when it starts with a new session.
- **Git branch:** the core reads it from `.git/HEAD`, also through the `gitdir:` file of a worktree, so it needs no git binary.
- **Extensions:** `/extensions` saves its changes and then reloads once; when that fails, it restores the saved choice. A bundled extension with `"hidden": true` (`echo`, for tests) is in no list.
- **Settings** ([ADR 0010](docs/adr/0010-settings-screen.md)): the `settings` client message asks for the options of the core (extension `den`), and for those of each loaded extension: first the `settings` of its `extension.json`, then those that it declared with `den.setting` while it loaded (`ExtensionSet.optionsOf`, [ADR 0029](docs/adr/0029-options-declared-at-load.md)). An option with several names is a `list` or `numbers` ([ADR 0035](docs/adr/0035-options-with-names.md)): `Preferences` fills its choices for `from`, and `Option.read` still takes the text with commas of an older den. The option of den with the type `tools` ([ADR 0045](docs/adr/0045-facts-about-a-tool.md)) gets its names and defaults from the registry, and `Option.toSave` keeps only what differs from them.
  - With `set` the core writes them to the file at once, also during a turn. Then it applies all saved changes, in the queue: a change of an extension's option reloads once, and a reload that fails restores the values of before. With `apply: false`, which the menu sends for each change, it only writes, and sends the `tools` when the top-level tools changed.
  - The options `model` and `level` count for a new den that got no `--provider`, `--model` or session to resume; `level` also with those flags. The `session` and `theme` messages have them as `default_model` and `default_level`, null for `last`, so that `/model` and `/thinking` can mark them.
- **Context:** the `context` client message asks for what the model gets: the system prompt by extension, or by the titled parts that an extension gives, the tools by extension, and the derived conversation by kind. A `message` entry is a part `message · <extension>` of its own at its place, and the kinds start again after it.
  - The system parts are those of the running or last turn. Before the first turn (`sent: false`) the core runs only `before_turn` handlers registered with `{preview = true}`, because the others may change something, such as a memory recall.
  - A provider can still change the form: `claude-code` adds cache breakpoints and tool changes.
- **Commands:** the `commands` client message asks for the core commands and the `den.command` ones. The TUI sends it when the word at the cursor starts with `/` and shows the matches in a popup under the input. Inside a text it shows only commands registered with `inline = true`, because the others work only at the start.
- **Arguments:** a command accepts only what it declares ([ADR 0034](docs/adr/0034-declared-arguments.md)). `Command.read` in [commands.dart](lib/src/core/commands.dart) splits what the user typed into subcommand and argument, and `CommandCall.problem` gives the error. For an argument with choices, `commands` has only `choices: true`. The `choices` client message asks for them: the core calls the function of the extension at once, outside the queue. When that fails, an `error` comes first and the list is empty. The core asks once more before it runs the command. The TUI asks when the cursor comes to such an argument, once until the popup closes.
- **Command lists** ([ADR 0034](docs/adr/0034-declared-arguments.md)): a command can return a list. [command_list.dart](lib/src/core/command_list.dart) checks it, and `command_end` has it as `list`. The core keeps the last list of each command with its argument.
  - Two client messages work on it, both outside the queue: `list` runs the command again, and `action` runs an action and then the command. Each answer is a `list` message. The `problem` in it, the error of the action, does not go into the event log.
  - The runs for one command follow each other, so an old list never replaces a newer one. Those of different commands do not wait for each other.
  - `den.ui.list_changed(name)` sends `list_changed`, and a client that shows the list asks again. The TUI also asks again after `/reload`.
  - In Lua, the functions of a list get ids. den frees them (`LuaExtension.release`) when a newer list replaces it, not when the command returns: after a wrong list, the one before stays, and its actions must run.
  - The TUI draws the rows with the component of a widget row (`PickerItem.row`). It opens no list over another menu, which can have changes that are not saved: it says so instead.
- **Files:** the `files` client message asks for the paths under the working directory: at most 50,000 files, with their directories. They come from `git ls-files`, or from a walk without hidden names and `node_modules` when git gives none. With `directory`, it has only the names in that one, and the answer names it. The TUI sends it when a word that starts with `@` opens the popup, and filters the list itself ([file_query.dart](lib/src/tui/file_query.dart)).

### State of the TUI

- The transcript shows no `/command`, only its result, as in pi: a hint, which replaces the hint right before it. One of several lines stays when another command follows.
- `/compact` and `/reload` show in the rule above the input while they run: the core sends `work` `{kind}` when a compaction, a reload or the summary of a branch starts, also one that starts by itself, and `work` without a kind when it is over (`Core._showWork`). While a `before_compact` handler can still postpone, the core sends no `work`: it waits for the answer. A compaction that runs also has a band, which is not one of `Transcript.blocks`: `Transcript.shown` puts it at their end, so nothing comes after it, and the `compact` message takes it away. At the message `reload`, the transcript drops hints, notes, release notes and each error without `ends_turn`. It comes before `shutdown` of the old set, so the errors of this reload stay.
- The unsent prompt is TUI state, because no extension can read the input: [prompt_draft.dart](lib/src/tui/prompt_draft.dart) saves it 300 ms after the typing pauses, and on a quit or a signal, to `<data-dir>/drafts/<key>.txt`, with the key of the prompt history. An empty input removes the file at once, unless it has the text of another den. The time of the file is that of the edit, so a save that waits does not replace a later text of another den. The next den in the directory puts it back.

## The claude-code provider

[extensions/claude-code/](extensions/claude-code/) uses the Claude subscription through `claude -p`. Claude Code acts only as the model ([ADR 0002](docs/adr/0002-claude-p-as-pure-model.md), [ADR 0003](docs/adr/0003-claude-code-relay.md)).

Each piece of state has one owner. The other parts call the functions of the owner and never change its tables:

| Module | What it owns |
| --- | --- |
| [session.lua](extensions/claude-code/session.lua) | What the next request of the session depends on: the native content of the replies (signed thinking), the changes of the tools and the prompt, the system messages of Claude Code, the default model. It writes them as records and reads them back. |
| [workers.lua](extensions/claude-code/workers.lua) | The pool of `claude` processes, the history that each one has seen, the talk over stdin and stdout, the retry and the idle limit. |
| [relay.lua](extensions/claude-code/relay.lua) | The loopback server of one worker and the state of its running turn: the request, the captured reply, the errors of the upstream. |
| [usage.lua](extensions/claude-code/usage.lua) | The last known Claude usage, its widget and its status item. |
| [billing.lua](extensions/claude-code/billing.lua) | The stop after a reply on overage, and the check of the billing variables. |
| [cli.lua](extensions/claude-code/cli.lua) | The result of the last login check. It finds and starts `claude` and lists the models. |
| [rewrite.lua](extensions/claude-code/rewrite.lua) | No state. It turns the request of Claude Code into the one that den sends: the same arguments give the same bytes. Its tests in [test/claude_code/](test/claude_code/) start no process. |
| [tools.lua](extensions/claude-code/tools.lua), [wire.lua](extensions/claude-code/wire.lua) | No state. The tools and the thinking level for Claude Code, and the shapes of a request. |

[init.lua](extensions/claude-code/init.lua) runs a turn with these parts and registers the provider, the events and the command. A turn:

1. The provider refuses to start when a variable that changes billing is set. After a reply that Claude billed as overage, it sends nothing until the reset time of the limit (without one, until `/reload`), unless `DEN_CLAUDE_CODE_ALLOW_USAGE_CREDITS` is on.
2. It starts a loopback relay with `den.http.serve`: `http://127.0.0.1:<port>/<random 256-bit path>`.
3. It starts `claude -p` with `ANTHROPIC_BASE_URL` set to the relay. A worker (process plus relay) is kept warm between calls when the next request exactly continues its history; see ADR 0003, "Process reuse". Any other request replays on a fresh worker.
   On Windows a `.cmd` or `.bat` shim runs through `cmd.exe`; den refuses one when its path or an argument holds `&`, `|`, `<`, `>`, `^` or `%`, which `cmd.exe` would interpret.
   The system prompt and the settings (the tools and the thinking level) go to `claude` in two files of `den.fs.temp`, so no other user can read them and they are gone after den closes.
4. It writes the history to stdin as zero-turn lines. The last user line starts the one real request.
5. The relay accepts one `POST /v1/messages` per call. A second request gets HTTP 400.
6. The relay places cache breakpoints, sends the body upstream with `den.http.open`, and streams the reply back.
7. The relay parses the SSE stream into den events. A `tool_use` becomes a den tool call. [extensions/lib/claude_messages.lua](extensions/lib/claude_messages.lua), which `http-providers` uses too, collects the blocks, the usage and the stop reason.
8. A turn whose `claude` and upstream give no output for 4 minutes (`DEN_CLAUDE_CODE_IDLE_TIMEOUT_MS`) hangs: den kills the process within one more such period. The limit is above the 180 s of the upstream request, and it does not run between turns. A warm process that hung before it sent a request is replaced once, as any failed continuation.

A switch to another provider drops the signed thinking and the tool tracking of the session: after a switch back, the provider replays den's neutral history only (ADR 0005). Its `models` list comes from the `initialize` answer of a probe process. It shows the full model ids (`claude-opus-5-6`, not `opus`), without `default`. That answer has no context window, so the extension keeps a table of windows by model id; an unknown model counts as 200k until its first reply reports the real window.

The thinking level goes into `CLAUDE_CODE_EXTRA_BODY` (pi's `buildExtraBody`). `off` sends adaptive thinking with effort `low` and no summary, so no thinking shows. `minimal`, `low` and `medium` send effort `low`, `high` and `xhigh` their own effort, all with summarized thinking. The core drops empty thinking deltas, so hidden thinking makes no block. Haiku keeps thinking disabled at every level. A level change starts a fresh worker.

The core answers 404 for any path outside the prefix and for any request with an `Origin` header. Auth headers pass through in memory only. The tests use [test/support/fake_claude.dart](test/support/fake_claude.dart) and [test/support/fake_upstream.dart](test/support/fake_upstream.dart).

## The http-providers extension

[extensions/http-providers/init.lua](extensions/http-providers/init.lua) reads `~/.den/providers.json` while it loads ([sample](docs/examples/providers.json)). Each entry registers one provider, an **endpoint**. DESIGN.md has the decisions about the file ("Models and providers").

- A missing file adds no providers. A file that does not parse shows in the status item `http-providers`.
- An entry without `api` takes its first model's.
- An entry with an unsupported `api`, a bad `baseUrl` or a literal `apiKey` still registers; its first use fails with a clear error.
- Each entry has a `secret` option in `/settings`, with the name of the entry as its key. It wins over `apiKey` ([ADR 0029](docs/adr/0029-options-declared-at-load.md)).
- `apiKey` and `headers` values take `$NAME` (an environment variable) or `!command` (its trimmed stdout; `sh -c`, `cmd.exe /c` on Windows). Headers can also be literal. The key resolves on first use and stays in memory; every error message has each resolved value replaced with `[redacted]`.
- `models`: the entry's `models` list (`id`, `name`, `contextWindow`, `reasoning`, `maxTokens`, `input`), else `GET <baseUrl>/models` (`data[].id`, window from `context_window`, `context_length` or `max_model_len`). `"type": "classifier"` models are skipped. Without `--model`, a turn uses the first model.
- Each API is one table in `apis`: `{list, stream}` plus optional `auth(key)` (default `authorization: Bearer <key>`) and default `headers`; an entry header of the same name wins. Key handling, the model list, SSE and errors are shared.
- `openai-completions`: `POST <baseUrl>/chat/completions` with `stream: true` and `include_usage`. Tool calls stream as argument fragments and are emitted at the end. Usage maps `prompt_tokens - cached_tokens` to `input` and `cached_tokens` to `cache_read`. A model with `reasoning: true` gets `reasoning_effort` from the thinking level (`xhigh` sends `high`, `off` sends none); `reasoning_content` deltas become thinking.
- `anthropic-messages`: `POST <baseUrl>/v1/messages` (the `baseUrl` has no `/v1`) with `x-api-key`, `anthropic-version: 2023-06-01` and `stream: true`. `max_tokens` is the model's `maxTokens`, else 32000. The list is `GET <baseUrl>/v1/models` (`display_name`, window from `max_input_tokens`, `reasoning` when adaptive thinking is supported). Tool results go into user messages. Usage maps `input_tokens`, `cache_read_input_tokens` and `cache_creation_input_tokens`. It collects a reply with the same module as `claude-code`, `extensions/lib/claude_messages.lua`; the cache breakpoints, the thinking levels and the errors are its own.
  - Caching (ADR 0003 goal): two `cache_control` breakpoints, on the system block (it covers the tools) and on the last block of the last message. Each call writes only the new tail and reads the rest.
  - Thinking: a model with `reasoning: true` gets `output_config.effort` from the level (`minimal` and `low` send `low`, `xhigh` sends `xhigh`) and `thinking: {type: adaptive, display: summarized}`. `off` sends effort `low` and no `thinking` field, because Claude 5 models reject `disabled`. Other models get neither.
  - Signed thinking: the native content of each reply with thinking stays in memory and in the records, by endpoint and by projection (text and tool calls). A den message replays it only on the same endpoint and model while the projection matches; else it replays den's neutral content. A new session or a switch to another provider drops it (ADR 0005). The derived history stays neutral.
- A non-200 answer fails the turn with `upstream status <code>: <error.message>`.

The tests use [test/support/fake_openai.dart](test/support/fake_openai.dart) and [test/support/fake_anthropic.dart](test/support/fake_anthropic.dart).

## The daily-use extensions

- **bash jobs** ([extensions/bash/init.lua](extensions/bash/init.lua)): `background` starts the process outside the turn, so a cancel does not kill it; `/reload` and the exit do. A `den.task` collects the output.
  - The end of a job sends a prompt with the job number and the exit code, but no output: only tool results pass through an extension that masks secrets, such as `redact`. The output of a running job stops at its last complete line, so such an extension never gets half a secret.
  - After `/new` a job runs on, without that prompt.
  - A stop from `/jobs` starts no turn: the model gets a message about it with the next prompt (`before_turn`), if the job is of this session.
  - The page of output in `/jobs` is no tool output, so `redact` does not mask it; the model and the event log never get it.
  - `den -p` refuses background jobs, because it exits at the end of the turn.
- **skills** ([extensions/skills/init.lua](extensions/skills/init.lua)): reads each `<place>/<name>/SKILL.md` once per load. Places in order, the first skill of a name wins: `.agents/skills` from the working directory up to the repository root, `~/.den/skills`, `~/.agents/skills`. The option `off` names global skills that do not load; it never turns off one of the project. `/skill:<name>` inside a prompt adds the instructions after the text (a `prompt` handler).
- **mcp** ([extensions/mcp/init.lua](extensions/mcp/init.lua), [ADR 0009](docs/adr/0009-mcp-servers.md)): connects in tasks from `session_start`; `before_turn` waits up to 10 s for servers that still start and whose tools are in the request. Its tools are deferred, except those of a `direct` server. So the system prompt has a line for each server, made only from `mcp.json` at the start of the session: a server that connects late or drops changes no byte of the request. A `tool_call` handler waits up to 60 s for the server of a tool that is not there yet, and the `deferred_tools` handler for a lookup. A stdio server is a `background` process, so a cancel stops the call and not the server. One that stopped starts again at the next call; den never repeats a call that was running. `shutdown` closes the input of each server and waits 500 ms. `/mcp` is a command list: each change of a state calls `den.ui.list_changed`, so the TUI opens it at once. In `den -p` it waits for the servers as a turn does.
- **clipboard** ([extensions/clipboard/init.lua](extensions/clipboard/init.lua)): on Alt+V a clipboard program writes a PNG to the temp directory of the system, and `[Image #<n>] ` goes into the input. A `prompt` handler adds the path of each image the prompt still names, and the model uses `read`. `insert` names the path too, for the answer of a form.
  - On Linux and macOS, `mktemp -d` makes a directory for each image that only the user can enter. On Windows, the temp directory belongs to the user.
  - den never deletes the images, so they are not from `den.fs.temp`. The system cleans up.
  - The numbers live until the exit. At `/reload`, a record takes them to the new extension, so a prompt that waits in the input keeps its images.

## Program status

[program_status.dart](lib/src/tui/program_status.dart) tells the terminal what den does. It uses open escape sequences, so any terminal app can read them; the Herdr GUI (`herdr-app` with `herdr-core`, a different program from [herdr](https://herdr.dev)) does. Only the TUI sends them. It is part of the TUI and not an extension, because the TUI owns the terminal.

- Title (OSC 2): `den - <session name> - <folder>`.
- State ([OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)), `app=den`: `idle` at the start and after a cancel, `working` during a turn or `/compact`, `done` after a turn, `error` after a failed one, and `blocked` with `kind=question` while a form is open, whatever the turn does. The message is the session name or the first line of the error, never a prompt, a reply or a question. den sends it without asking for support: a terminal must ignore an unknown sequence.
- Resume command ([OSC 7577](https://control-codes.page/proposals/osc-7577/)): `den [--data-dir <dir>] [-e <dir>] [--disable <name>] -r <id>`, signed with `OSC7577_TOKEN`; without that variable den sends none. `/new` and `/resume` replace it.
- A quit clears all three. SIGTERM and SIGHUP do not, so the terminal can reopen the session after a reboot.
- A shell profile that replaces the shell (Lig) loses the resume command. So the `herdr` extension of [den-extensions](https://github.com/saifymatteo/den-extensions) also keeps a resume record of its own; its source describes it. It depends on the `reason` of the `shutdown` event: only `quit` removes the record; `signal` and `reload` keep it.

## The look

The TUI has one look of its own ([ADR 0018](docs/adr/0018-a-look-of-its-own.md)); extensions add status items and widgets, and change parts of the look. The core only checks and forwards the data; the TUI renders it.

[docs/extensions.md](docs/extensions.md) describes the `den.ui` functions for the authors of extensions, and [extension_ui.dart](lib/src/core/extension_ui.dart) checks their arguments. The `session` message has all that they set, so a client can join at any time.

- `den.ui.status`: the item shows without its id, so the text names itself. `position` only sets the first order.
- `den.ui.style`: each call replaces the sections it names. A section that was never set keeps the look of den. The core refuses unknown sections, fields and values with an error.
- A color of an extension is `#rrggbb` or one of the names in [colors.dart](lib/src/core/colors.dart), which the theme of the client fills in ([ADR 0019](docs/adr/0019-themes.md)). The core keeps only the name of the theme, the option `theme`, and the options `motion` and `icons`; a `theme` message follows a change. In the TUI, take colors from `Palette`, never from `Colors`.
- `den.ui.widget` ([ADR 0017](docs/adr/0017-widgets.md)): the core checks the table, removes control characters and sends the widget with the id `<extension>/<id>`.
- The client message `widgets` saves the order and visibility of all items under `widgets` in `settings.json`: the widgets by that id, the items of den as `den/<name>`, and the status items as `status:<id>` ([ADR 0026](docs/adr/0026-a-lively-look.md)). The core answers `widget_places`.
- `den.ui.loaded` ([ADR 0027](docs/adr/0027-show-what-loaded.md)): the core keeps the names and sends nothing. The `session` message has them as `loaded`, with the kind `extensions` that the core adds; `/reload` sends a `loaded` message. It is null, and the message is not sent, when the option `show_loaded` is off. The TUI shows the block only for a `session` message without a `transcript`, and after `/reload`.
- The TUI builds its screen in a `LayoutBuilder`, because the width decides between the sidebar and the line under the input. Nocterm unmounts what a `LayoutBuilder` drops only in the next frame, so the TUI calls `finalizeTree` after each frame; without it, the timer of a dropped part hits an inactive element.
- The `meter` event gives extensions `{used, limit}` after `session_start` and `branch`, and with each `meter` message.
- `den -p` prints the status items to stderr.

## Tests of extensions

`den test <directory>` runs each `*_test.lua` under `test/` of an extension, or of every extension of a collection. The other Lua files in `test/` are helpers, which a test loads as `require("test.<name>")`. A normal den loads nothing from `test/`.

1. den runs the file once to find its tests. No session runs then, so the top of the file can use only what works while an extension loads.
2. For each test, den makes a temp directory with a home, a working directory and a data directory (`~/.den`), and writes the files and settings that the test names.
3. It starts a core there with the extension and `echo`, and without the other bundled extensions. The environment has only `HOME`, `USERPROFILE`, `TMPDIR`, `DEN_ECHO_SCRIPT` and what the test sets. Child processes also get `PATH` and the few others that every process needs.
4. It runs the file again in a Lua state of its own, with [test.lua](lib/src/lua/test.lua) as the main chunk, and then the test with that name. This state has the modules, the capabilities and the limits of the extension, but shares no data with it.
5. `den.test` sends `test.*` requests. [extension_tests.dart](lib/src/extension_tests.dart) serves them with the registry and the client protocol of the core. `test.prompt` raises for each `error` message of its turn, because a failed handler does not fail a turn. Any other request goes through the usual gate. An extension in a normal den has no `test.*` functions.

What a test file registers itself, such as a tool with `den.tool`, stands beside the extension until `/reload`. So a test can bring the tool whose output a `tool_output` handler changes.

A test fails with an error, or after 30 s (its option `timeout`). den exits with 1 when a test fails or when there is none. The tests of the den modules are in [test/den_modules/](test/den_modules/); `dart test` runs them.

## Build and bundling

- [hook/build.dart](hook/build.dart) compiles `vendor/lua-5.4.9/src` and [native/den_shim.c](native/den_shim.c) into one library, `den_lua`. `dart test`, `dart run` and `dart build cli` run the hook. No system Lua is used.
- [tool/bundle.dart](tool/bundle.dart) embeds `prelude.lua`, `test.lua`, the den modules, the types for editors (`types/`), the collection of bundled extensions, `extensions/`, and `CHANGELOG.md` into [lib/src/bundled.g.dart](lib/src/bundled.g.dart). It takes the extensions that `extensions/collection.json` names, their modules, and the modules that they share in `extensions/lib/`. The binary is self-contained. The tool formats its output.
- [tool/package.sh](tool/package.sh) builds the archive of a release. Beside the binary, it puts the guides of [docs/](docs/), their examples and `schemas/`. `context` tells the model where they are ([ADR 0030](docs/adr/0030-docs-for-the-agent.md)). `test/docs_test.dart` checks their links and JSON examples.
- `test/bundle_test.dart` fails when `bundled.g.dart` is out of date.
- [tool/schemas.dart](tool/schemas.dart) writes the JSON schemas in [schemas/](schemas/). It takes the options, keys, colors, themes and capabilities from the code; the fields of `mcp.json`, `providers.json`, `extension.json` and `collection.json` it lists itself. Editors read them from the branch `main` (`schemaUrl`). `test/schemas_test.dart` fails when they are out of date.

## Invariants

A change must keep all of these true.

- The core has no provider, no tool and no provider-specific code.
- Data crosses Dart and Lua only as JSON strings.
- Lua errors never cross Dart frames; Lua never calls into Dart.
- Each extension has its own Lua state; one failing extension does not stop the others.
- The memory cap and the instruction budget apply to every resume.
- A host function runs only when the table `hostFunctions` declares it and the manifest grants its capability.
- `fs:cwd` paths resolve inside the working directory, symlinks included.
- The event log is append-only; compaction appends, it never deletes.
- `deriveHistory` and `meter` are pure: same entries in, same result out.
- An inner call never reaches the model, and never ends after its parent.
- Text that changes during a session never goes into the system prompt. Earlier messages keep their bytes until a compaction.
- Clients know the core only through the client protocol. A new message or field is defined in `protocol.dart`.
- A wrong client message, or queued work that fails, gives an `error`; the work after it still runs.
- `den.http.serve` binds only to 127.0.0.1 and uses a random path prefix.
- Tokens and auth headers never reach the event log, a status item, an error, a message to a client or a file, except `<data dir>/auth.json`, which only the user can read ([ADR 0012](docs/adr/0012-secrets-in-auth-json.md)).
- A signal leaves no child process behind (see "Signals").
- No child process gets `OSC7577_TOKEN`; with it, a command could register what the terminal runs after a restart.
- A cancel kills every process the turn started, with its children, except `background` ones. The exit of den kills all.
- Image bytes never enter a Lua state or a client message. In the event log, only `image` entries have them.
- `lib/src/bundled.g.dart` matches `prelude.lua`, `test.lua`, `den/` and `types/` in `lib/src/lua/`, `extensions/` and `CHANGELOG.md`.
- Linux, macOS and Windows all work.
