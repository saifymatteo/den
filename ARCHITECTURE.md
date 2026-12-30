# Architecture

This file is a map of the code as it is today. It does not describe plans. For the reasons behind the design, read [DESIGN.md](DESIGN.md). For single decisions, read the ADRs in [docs/adr/](docs/adr/).

## Overview

```
 bin/den.dart ─► lib/src/cli.dart
                   │  TUI client (lib/src/tui/tui.dart)  or  headless client (-p)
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
   context      before_turn: cwd, platform, date, global, parent and project AGENTS.md or CLAUDE.md
   skills       before_turn: the list of Agent Skills; a /skill:<name> command for each
   web          tools: fetch and search, through Exa or a server of the user
   clipboard    Alt+V: puts the image on the clipboard into the prompt
   agent-messages  tool: message_agent, for agents in other Herdr GUI terminals
   agents       tool: delegate, which runs a subagent as a den of its own
   session-rename  names a session from its first prompt
   changes      widget: the uncommitted changes of the git repository
   meter        widget: how full the context window is
   echo         provider: plays a scripted reply list (tests, smoke runs)
   claude-code  provider: `claude -p` through a loopback relay
   http-providers  providers: the endpoints of ~/.den/providers.json
   mcp          tools of the MCP servers in mcp.json
   hindsight    memory: autoInject, retain on stop, hindsight_* tools
   redact       tool_output, tool_result: masks secrets in tool output
   herdr        reports idle/working, the resume command and release to a herdr pane;
                keeps the session in a Herdr GUI terminal label, for the shell profile to reopen
```

`findExtensions` in [extensions.dart](lib/src/core/extensions.dart) gives the load order: bundled, installed (`den install`), then each `--extension <dir>`. A later one replaces an earlier one of the same name. An extension does not load when its name is in `disabled` of `<data dir>/settings.json`, when its manifest has `"default": false` and its name is not in `enabled` there, or when it is in `--disable <name>` (repeatable; `CoreOptions.disabled`; an unknown name stops the start). An installed one that is missing, or that declares more capabilities than the user approved, gives a warning, and a bundled one of its name loads instead. At the start, one of these two kinds whose Lua code fails to load is skipped with a warning, and nothing that it registered stays; a bundled one that fails stops the start. One from `--extension` always loads, also when its name is disabled ([ADR 0008](docs/adr/0008-extension-settings-and-installs.md)).

## Files

| Path | Role |
|---|---|
| [bin/den.dart](bin/den.dart) | Entry point. Calls `runCli`. |
| [lib/src/cli.dart](lib/src/cli.dart) | Parses flags. Starts the core, then the TUI or the headless client. |
| [lib/src/extension_commands.dart](lib/src/extension_commands.dart) | `den list`, `install`, `remove` and `update` of extensions. A git source is fetched to `<data dir>/extensions/.new-*`, checked, then renamed to `<data dir>/extensions/<name>`. All extensions of a git collection share `<data dir>/extensions/collection@<hash of the source>`, and `directory` of each in `settings.json` is its place there. The rename and the write of `settings.json` succeed together, or the old files come back. A checkout goes when no installed extension uses it. |
| [lib/src/extension_tests.dart](lib/src/extension_tests.dart) | `den test`: runs the Lua tests of an extension, each beside a core of its own. See "Tests of extensions". |
| [lib/src/signals.dart](lib/src/signals.dart) | The signals that end den. |
| [lib/src/release_notes.dart](lib/src/release_notes.dart) | The changelogs of den and of extensions that are not bundled: what is new since the versions in `<data dir>/changelog.json`, and `/changelog` ([ADR 0020](docs/adr/0020-changelogs.md)). Only the TUI uses it. |
| [lib/src/update.dart](lib/src/update.dart) | `den update`: finds the latest release and runs its `install.sh` or `install.ps1` on the installed directory. `tool/package.sh` writes the version to `den-version` there; a build that is not a release does not update. |
| [lib/src/tui/tui.dart](lib/src/tui/tui.dart) | Terminal client (Nocterm). Knows the core only through the client protocol. Holds the parts below, gives each its messages and keys, and lays out the screen. |
| [lib/src/tui/transcript.dart](lib/src/tui/transcript.dart) | What the conversation shows: the blocks, the prompts that wait, and whether work runs. Follows the messages of the core and draws nothing. |
| [lib/src/tui/block_view.dart](lib/src/tui/block_view.dart) | Draws one block of the transcript. |
| [lib/src/tui/prompt_editor.dart](lib/src/tui/prompt_editor.dart) | The input: editor keys, the prompts sent before, and the completion popup. |
| [lib/src/tui/menus.dart](lib/src/tui/menus.dart) | The commands that open a menu, such as `/model` and `/settings`: `run` starts one, `receive` opens it when the core answers, `current` is the open one. |
| [lib/src/tui/status.dart](lib/src/tui/status.dart) | The status items, the context meter, and the last line of a screen without a sidebar. |
| [lib/src/tui/look.dart](lib/src/tui/look.dart) | The sections of `den.ui.style`. |
| [lib/src/tui/theme.dart](lib/src/tui/theme.dart) | The themes: the built-in ones, the files of the user in `themes/`, and `Palette.of`, which gives a component its colors. |
| [lib/src/tui/format.dart](lib/src/tui/format.dart) | Short texts for token counts, tool groups and call arguments. |
| [lib/src/tui/picker.dart](lib/src/tui/picker.dart) | Picker: a filtered list of items `(id, label, detail)` to choose one from. `/resume`, `/model` and `/extensions` use it. |
| [lib/src/tui/widgets.dart](lib/src/tui/widgets.dart) | Holds the widgets of extensions with their places, and draws them: the sidebar with the session above them, the panel, and the summary row. |
| [lib/src/tui/prompt_history.dart](lib/src/tui/prompt_history.dart) | Prompt history of the TUI: `<data-dir>/prompts/<key>.jsonl` per working directory, one JSON string per line. The key is a 64-bit FNV-1a hash of the absolute path (on Windows with `/` and in lower case). Not part of the event log. |
| [lib/src/tui/markdown.dart](lib/src/tui/markdown.dart) | Markdown replies, on the `markdown` package. `splitBlocks` finds the source of each block, for the copy buttons. |
| [lib/src/tui/table.dart](lib/src/tui/table.dart) | A table in a grid, whose cells wrap on a narrow screen. |
| [lib/src/tui/band.dart](lib/src/tui/band.dart) | The tinted band with a bar, for prompts, messages of extensions and tool groups. |
| [lib/src/tui/keymap.dart](lib/src/tui/keymap.dart) | The actions with their default keys, and `keybindings.json`, which `/keys` writes and `/reload` reads again. TUI state, not core state. |
| [lib/src/tui/copy_button.dart](lib/src/tui/copy_button.dart) | The copy buttons in their line, and the line above a code block. |
| [lib/src/tui/copy_cell.dart](lib/src/tui/copy_cell.dart) | A part of the transcript that shows its copy buttons under the mouse. |
| [lib/src/tui/scroll_thumb.dart](lib/src/tui/scroll_thumb.dart) | The thumb at the right edge of the transcript. |
| [lib/src/tui/spinner.dart](lib/src/tui/spinner.dart) | The `Working` line. It has its own state, so a frame does not rebuild the transcript. |
| [lib/src/tui/copy_area.dart](lib/src/tui/copy_area.dart) | Reads the text that a mouse drag or a double click selects, in the transcript or in one other part of the screen (sidebar, popup, last line); the TUI copies it through OSC 52. |
| [lib/src/tui/backend.dart](lib/src/tui/backend.dart) | Nocterm stdio backend for the TUI: turns off `icrnl` so Ctrl+J differs from Enter, gives each Enter outside a bracketed paste a read of its own (Nocterm reads one read as one paste), translates Ctrl+End and old-style Alt+Backspace (Nocterm reads neither), drops sideways wheel reports and the modifiers of the others (Nocterm reads both as a held button), and restores the saved tty settings on exit. |
| [lib/src/tui/program_status.dart](lib/src/tui/program_status.dart) | Window title, state (OSC 7501) and resume command (OSC 7577) for the terminal. See "Program status". |
| [lib/src/core/core.dart](lib/src/core/core.dart) | Agent loop, sessions, choice of the model, and the host functions that need a running core. |
| [lib/src/core/protocol.dart](lib/src/core/protocol.dart) | The client protocol: every message in both directions with its fields, and the checks. The core checks what a client sends: a wrong field gives an `error` that names it. The test harness checks what the core sends. Pure functions. |
| [lib/src/core/core_options.dart](lib/src/core/core_options.dart) | How den was started: flags, directories, environment. |
| [lib/src/core/extension_set.dart](lib/src/core/extension_set.dart) | One loaded set of extensions with its processes, streams and temp files; calls the gate and then the host function. `/reload` replaces it. |
| [lib/src/core/host_functions.dart](lib/src/core/host_functions.dart) | The table of the host functions: capability, whether each works while an extension loads, and what serves it. |
| [lib/src/core/capabilities.dart](lib/src/core/capabilities.dart) | The capability gate before each host function. |
| [lib/src/core/hooks.dart](lib/src/core/hooks.dart) | The events of `den.on`, each with the rule that combines the answers of its handlers, and the one loop that calls handlers. |
| [lib/src/core/files.dart](lib/src/core/files.dart) | `den.fs.read`, `write`, `list` and `temp`. |
| [lib/src/core/extension_ui.dart](lib/src/core/extension_ui.dart) | `den.ui`: checks and keeps the status items, the look and the widgets, and sends each change. |
| [lib/src/core/preferences.dart](lib/src/core/preferences.dart) | Answers `/extensions`, `/settings` and `/widgets`: reads and saves the choices of the user. |
| [lib/src/core/session_views.dart](lib/src/core/session_views.dart) | What `/tree` and `/context` show. Pure functions. |
| [lib/src/core/git.dart](lib/src/core/git.dart) | The branch of the working directory, without a git binary. |
| [lib/src/core/extensions.dart](lib/src/core/extensions.dart) | Manifests, extension sources, registry. |
| [lib/src/core/modules.dart](lib/src/core/modules.dart) | Reads the Lua modules of a directory, for den and for `tool/bundle.dart`, and the test files for `den test`. |
| [lib/src/core/collection.dart](lib/src/core/collection.dart) | Reads and checks `collection.json`, and finds the collection of an extension. |
| [lib/src/core/settings.dart](lib/src/core/settings.dart) | `<data dir>/settings.json`: the options of `/settings`, disabled and installed extensions. `<data dir>/auth.json` (mode 600): the options of type `secret`, `{extension: {key: value}}`. A write keeps unknown keys and a linked file. |
| [lib/src/core/widgets.dart](lib/src/core/widgets.dart) | Checks the tables of `den.ui.widget`; the places of the widgets in `settings.json`. |
| [lib/src/core/event_log.dart](lib/src/core/event_log.dart) | Append-only JSONL event log. |
| [lib/src/core/history.dart](lib/src/core/history.dart) | Derived history and compacted path. Pure functions. |
| [lib/src/core/meter.dart](lib/src/core/meter.dart) | Token meter. Pure function. |
| [lib/src/core/proc.dart](lib/src/core/proc.dart) | `den.proc`: processes, streamed output, tree kill. On Linux and macOS each process gets a session of its own (`den_own_session` in the shim), so an interactive shell cannot take the terminal from den; a program that asks for a password on the terminal, such as `sudo`, fails. |
| [lib/src/core/http.dart](lib/src/core/http.dart) | `den.http`, `den.http.open`, `den.http.serve`. |
| [lib/src/core/images.dart](lib/src/core/images.dart) | `den.fs.image`: the image store, scaling, and the bytes in request bodies. |
| [lib/src/core/confine.dart](lib/src/core/confine.dart) | Path helpers, and the path check for the `fs:cwd` capability. |
| [lib/src/lua/ffi.dart](lib/src/lua/ffi.dart) | FFI bindings to the shim and a few Lua stack calls. |
| [lib/src/lua/host.dart](lib/src/lua/host.dart) | One Lua state per extension; runs tasks as coroutines. |
| [lib/src/lua/prelude.lua](lib/src/lua/prelude.lua) | The `den` API, `den.json` and `require`. |
| [lib/src/lua/den/](lib/src/lua/den/) | The den modules, one file each: `den.paths` (the home, den and pi directories, and joining paths), `den.sse` (reads server-sent events), `den.frontmatter` (the fields at the top of a Markdown file), `den.text` (cuts text at a whole character), `den.mask` (hides given secrets in a text). |
| [lib/src/lua/test.lua](lib/src/lua/test.lua) | `den.test`: the functions of a test file. Only `den test` loads it. |
| [native/den_shim.c](native/den_shim.c) | Sandbox in C: memory cap, instruction budget, safe libraries. |

## Life of one turn

[`Core._turn`](lib/src/core/core.dart) runs these steps. One turn runs at a time. A prompt that arrives during a turn joins it (step 9); see "Prompts and steering".

1. The client sends `{type: prompt, text}`.
2. The core appends a `user` entry to the event log and sends a `prompt` message.
3. The core fires `before_turn` with the prompt, the session name and the first prompt that the user typed in the session. Each string a handler returns joins the system prompt.
4. The core checks the meter. At the option `compact_at` (80 % of the context window by default) it compacts first (see step 11).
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
11. Compaction ([`_compact`](lib/src/core/core.dart)): the provider summarizes everything before the last user prompt (`purpose: compact`, no tools). The `compact` hook can replace the summary. The core appends one `compact` entry `{from, to, summary}`. The client message adds the used tokens `before` and `after`, and the `prompts` and `tool_calls` that the summary replaces; the TUI shows them, and the summary on a click or Ctrl+O. With no new prompt to summarize, nothing happens. `/compact` runs the same code.

A `cancel` message kills the processes and closes the HTTP streams that the running turn started. A cancelled turn asks the provider no more and runs no further tool. The text that a reply had so far becomes an `assistant` entry (stop reason `cancelled`) without its thinking and tool calls, and a compaction that was running leaves no entry. The client gets the error `cancelled` and `turn_end`.

[`runHandlers`](lib/src/core/hooks.dart) calls the handlers of every event, one after another in load order. A handler error becomes an `error` message; the other handlers still run. The enum `Event` in the same file holds the rule of each event: collect (`before_turn`), first block wins (`tool_call`), last text wins (`compact`), replace (`prompt`, `tool_output`, `tool_result`: the next handler gets the changed value), or no answer. A new event is one entry there.

## Signals

- SIGTERM and SIGHUP (a closed terminal), and SIGINT in `den -p`, call `Core.terminate`. Windows has no SIGTERM. In the TUI, SIGINT stays Ctrl+C.
- `terminate` cancels the running turn, drops the prompts that wait, and waits up to 5 s for the turn and the `stop` handlers. Then it runs `shutdown` (up to 3 s) and kills every process. `den -p` prints no answer then, and exits with 128 plus the number of the signal.
- A signal that den was started to ignore stays ignored, so `nohup den -p` survives a logout.
- After a hangup each write to the terminal fails. The TUI catches that error, because it would end den before the core closed.
- A signal while den still starts ends it at once, as before.

## Prompts and steering

- A prompt comes from a client (`prompt` message) or from an extension (`den.prompt`). Its `user` entry is `{text, label, from}`: `label` is what clients show for a long text, `from` the extension. The derived history has only the text.
- `prompt` handlers run before a prompt enters the history, steered or not. A string they return is what the model gets; what was sent becomes the `label`.
- A prompt that arrives during a turn waits in `_waiting`. After the tool calls of a reply, `_steer` appends each one as a `user` entry and fires `steer`; `before_turn` does not run for it. Without a further tool call, it starts the next turn. After a cancel too.
- A prompt behind a queued command (`/new`, `/model`) never joins the running turn: it waits for the command.
- `notes` in the `user` entry names what extensions added, such as `skill grilling`: from `{text, note}` of a `prompt` handler, or `note` of `den.prompt`. `request` is the part of an extension's prompt that the user typed.
- The TUI shows a prompt of an extension, and each addition, as a closed block of its own (`▸ skill grilling`), not as a prompt of the user. A click or Ctrl+O shows the text.
- A prompt or a command that the core did not take yet shows above the input: `queued, after this step` (the prompt joins the running turn) or `queued, after this turn`. The `prompt` message moves it to the transcript, to the place where the model got it.
- The `prompt` client message `{text, label, from, notes, request, steered}` marks each prompt that enters the history. A steered one has no `turn_end` of its own.
- `command_end` has `prompted: true` when the command sent a prompt, so `den -p "/skill:x"` waits for the turn. It has `failed: true` when the command failed. `den -p` exits with 1 for that and for a failed turn (`turn_end` without a text), not for another `error`, such as that of a handler.
- A prompt of an extension is dropped when den closes, when `/new` or `/resume` replaced its session, or when `/reload` replaced the extension.

## Keys of extensions

- `den.key(key, fn)` takes a letter or a digit with Ctrl, Alt or both. `{action, description}` names it for `/keys`. The `session` message has the `keys` as `{key, action, description}`; `/reload` sends a new `keys` message.
- [Keymap](lib/src/tui/keymap.dart) finds the action of a key press: first the keys of the user in `<data dir>/keybindings.json`, then the defaults of den, then those of the extensions. For an action of an extension the TUI sends `{type: key, key}` with the key that the extension registered. The core runs the handler at once, also during a turn.
- `den.ui.insert(text)` sends `insert`; the TUI puts the text into the input at the cursor. A headless client ignores it.

## Images

- `den.fs.image(path)` stores a copy in `<data-dir>/images/<sha256>.<ext>` and returns `{id, media_type, width, height}`. It scales down an image above 2000 pixels or 3.75 MB, in an isolate, and writes a cut JPEG anew.
- A tool returns such references in `images`. The `tool_result` entry, the client message and the derived history hold `{id, media_type, bytes}` only; the meter counts 1600 tokens for each.
- A provider writes `den-image:<id>` where its API takes base64. `den.http.open` replaces the marker with the bytes, so they never enter a Lua state. The marker must be a whole JSON string or end a base64 data URL; in running text it stays text.
- `claude-code` sends Claude Code the text of such a result only; the relay puts the image into the request.
- `anthropic-messages` sends image blocks inside the tool result, except to a model whose `input` lists no `image`.
- `openai-completions` sends the images in a user message after the tool results, to models with `image` in `input` (or that the endpoint lists with vision). A model that gets no images gets a note.
- The derived history keeps at most 20 MB and 80 images, because an API refuses a larger request. Past that, all earlier images leave it at once, with a note; the event log keeps them.
- A `tool_result` handler that returns no `images` leaves those of the tool.

## Dart and Lua

- Data crosses the boundary only as JSON strings ([ADR 0001](docs/adr/0001-lua-extensions-gated-by-spike.md)).
- Each call into Lua is a task: a new coroutine that runs the function that [prelude.lua](lib/src/lua/prelude.lua) returns. The shim keeps it in the registry of the state.
- A host function yields `{op, args}` as JSON. [host.dart](lib/src/lua/host.dart) serves it, then resumes the coroutine with `{value}` or `{error}`.
- Lua never calls into Dart. Every shim call that can allocate runs inside `lua_pcall`, so a Lua error never unwinds through a Dart frame.
- The shim gives each state a 64 MB allocator cap and an instruction budget of 200 million per resume. The budget hook re-arms itself, so `pcall` cannot swallow it. The main state has no hook, so no code of an extension runs there, and `setmetatable` refuses `__gc`, because Lua runs finalizers with the hooks off. The budget counts Lua instructions only: one long call of a C function, such as `string.find` with a pattern that backtracks much, can still hold den.
- Safe libraries only: base, coroutine, table, string, math, utf8. `dofile` and `loadfile` are removed. `load` accepts text chunks only.
- **Modules** ([ADR 0021](docs/adr/0021-extension-modules-and-collections.md)): `require("text.cut")` runs `text/cut.lua` of the extension, once per Lua state. [modules.dart](lib/src/core/modules.dart) reads all of its Lua files when den finds the extension, and their texts go into the state with the `load` message. So `require` never leaves Lua: it reads no file and needs no capability. A module runs in the task that requires it, under the same limits, and it can call host functions. When another task needs it meanwhile, that one waits. Names with a further dot (`.git`, `a.b.lua`), links to directories, links to files outside of the directory, and `test/` hold no modules. The den modules (`den.<name>`, embedded in the binary) go into each state too; a file of an extension under `den/` never loads. A den module calls no host function that needs a capability while it loads.
- **Collections**: `collection.json` is `{"extensions": ["<directory>", …]}`. Each name is a plain directory beside the file: no path, no link and not `lib`, because a collection comes from someone else. [collection.dart](lib/src/core/collection.dart) refuses all else with an error that names the file. When den reads an extension, it looks for `collection.json` in the parent of its real directory. If that file names the extension, the modules in `lib/` go into its Lua state too; a module of the extension with the same name wins. Each extension gets its own copy, so no state is shared. The root of a collection is never an extension itself.
- An extension error, a memory error or a budget error fails only that call. The other extensions keep working.

## Capabilities

Each extension declares capabilities in `extension.json`. The table `hostFunctions` in [host_functions.dart](lib/src/core/host_functions.dart) declares each host function once: its capability, whether it works while an extension loads, and what serves it. The gate in [capabilities.dart](lib/src/core/capabilities.dart) (`checkedCall`) reads it before each call. It refuses a function that the manifest does not grant, and one that the table does not declare. A new host function needs a line in the table and one in `test/host_functions_test.dart`. An extension whose manifest names a capability that den does not know does not load, wherever it comes from.

| Capability | Host functions |
|---|---|
| `fs` | `den.fs.read`, `den.fs.write`, `den.fs.list`, `den.fs.image` (any path), `den.fs.temp` (a file in a temp directory that only the user can enter; den deletes it at `/reload` and at its exit, after it killed the processes) |
| `fs:cwd` | the same functions, only inside the working directory (symlinks resolved); `den.fs.temp` as with `fs` |
| `env` | `den.env` (the environment of den, plus `<data dir>/.env`; without a name, all of it as a table) |
| `proc` | `den.proc.spawn`, `den.proc.which`, process methods |
| `http` | `den.http`, `den.http.open` and its response methods |
| `http.serve` | `den.http.serve` and its request methods |
| `prompt` | `den.prompt` |
| `secrets` | `den.secrets` (the secrets of every extension; its own ones an extension gets from `den.setting`) |
| none | `den.tool`, `den.remove_tool`, `den.cancelled`, `den.provider`, `den.on`, `den.command`, `den.key`, `den.ui.status`, `den.ui.style`, `den.ui.widget`, `den.ui.insert`, `den.setting`, `den.platform`, `den.executable`, `den.cwd`, `den.date`, `den.now`, `den.sleep`, `den.record`, `den.name`, `den.task`, tool output, provider `emit` |

With the core option `confine_files` on (off by default), `fs` acts as `fs:cwd` for an extension with `"confinable": true` in its `extension.json`: `read`, `write` and `edit`. `bash` stays free, so this is no sandbox ([ADR 0015](docs/adr/0015-confine-file-tools.md)).

Bundled grants: `bash` proc, prompt; `read`, `edit`, `write` fs; `context` env, fs; `skills` env, fs, prompt; `web` env, http; `clipboard` env, fs, proc; `agents` env, fs, proc, prompt; `echo` env, fs; `claude-code` env, fs, proc, http, http.serve; `http-providers` and `mcp` env, fs, http, proc; `hindsight` env, fs, http, proc; `redact` env, secrets; `herdr`, `agent-messages` and `session-rename` env, proc; `changes` proc; `meter` none.

## Event log and sessions

- `--session-dir` (`CoreOptions.sessionDir`) replaces the data dir for the event logs only, so the sessions of subagents stay out of `--continue`, `/resume` and the last model.
- One session is one file: `<data-dir>/sessions/<UTC start time>-<random id>.jsonl`. The default data dir is `~/.den`.
- Each line is one entry: `{id, parent, type, ts, data}`. `ts` is UTC ISO 8601.
- Entry types: `session_start`, `user`, `assistant`, `tool_call`, `tool_result`, `compact`, `branch`, `error`, `name`, `model`, `record`.
- **Records** ([ADR 0014](docs/adr/0014-records-of-extensions.md)): `den.record(data)` appends a `record` entry `{extension, data}`. The extension gets its own records of the active branch as `records` in `session_start` and `branch`. The derived history, the meter and the `transcript` leave them out. `claude-code`, `http-providers` and `hindsight` keep there what the start of the next request depends on, so the prompt cache holds after a restart, `/reload`, `/fork` and `/tree`.
- The `level` client message sets the thinking level from the next provider call. The core appends a `model` entry `{provider, model, level, context_window}` and sends a `model` client message. A resumed session continues on the provider, model and level of its last `model` entry; the derived history ignores it. A provider that is not loaded gives a warning, and the chosen provider stays. `--model` keeps the chosen provider. A new session without `--provider` starts on the model that `/settings` names, else on the last model of the newest session in the data dir, any working directory ([`EventLog.lastModel`](lib/src/core/event_log.dart)); with no session, den asks for `--provider`. A new session on a known model appends a `model` entry at its start, so the next start finds it.
- The `models` client message asks for the models of every provider. The core answers `models` `{models: [{provider, model, name, context_window}]}`. A provider registers an optional `models` function; it runs once per core, and its list is kept. A provider without a list shows once with model null.
- The `model` client message `{provider, model}` switches both from the next turn (model null: the provider's default). It also appends a `model` entry and sends a `model` client message. After each change of provider, model or level the core fires the `model` hooks with `{provider, model, level}`.
- The context window of the meter is the window of the current model: the model list gives it at a switch, a `usage` event with `context_window` replaces it, and else the provider's registered window holds. A switch sends a `meter` message. When the history no longer fits the new window, the next turn compacts first (step 4 below). The derived history is neutral, so a switch needs no conversion (ADR 0005).
- `/name <text>` is a core command. It appends a `name` entry `{name}` and sends a `name` client message. The latest entry wins; the derived history ignores it. An extension names the session with `den.name(text, {session})`, but only while it has no name, and only when `session` is still the running one.
- The core appends and flushes each entry. It never rewrites the file.
- `/new` closes the log and starts a new session in the same working directory: a new file, a `session_start` entry, the `session_start` hooks, then a new `session` message to the client.
- `/reload` is a core command: it loads every extension and `<data dir>/.env` again, and the session goes on (same log, model and level). The core loads the new set (`ExtensionSet` in [extension_set.dart](lib/src/core/extension_set.dart)) before it stops the old one. A set that fails to load, or that lacks the current provider, is an `error`, and the old set stays. Then the core waits for `stop` work, fires `shutdown` on the old set, kills its processes, closes its servers and Lua states, removes its status items and style, and fires `session_start` (`resumed: true`, with the history) on the new one. The extensions lose what they kept in memory, but get their records back (see "Records"). So a reload, or an extension turned on or off, leaves the start of the request as it was, and the prompt cache holds: a new tool is a `tool_addition` late in the request (models with the tool changes beta only; elsewhere the tools stand before the conversation, and a change of them writes the whole context again). A tool whose definition changed has no such block and costs the cache once. Bundled extensions come from the binary: to work on one, start den with `--extension extensions/<name>`. `/extensions` saves its changes and then reloads once; when that fails, it restores the saved choice. It shows the optional `description` of each `extension.json`. A bundled extension with `"hidden": true` (`echo`, for tests) is in no list.
- The `settings` client message asks for the options that `/settings` shows ([ADR 0010](docs/adr/0010-settings-screen.md)): those of the core (extension `den`) and those that `settings` in the `extension.json` of each loaded extension declares. The core answers `settings` `{settings: [{extension, key, type, label, …, value}]}`. With `set` it saves them; a change of an extension's option reloads once, and a reload that fails restores the old values. The model and level of the core count for a new den that got no `--provider`, `--model` or session to resume; the level also with those flags.
- `/fork` is a core command: it copies the active branch into a new file, names it `<name> (fork)`, and goes on there. The copy has the records too, so the prompt cache of the old session serves the new one.
- The `tree` client message asks for the entries of all branches; the core answers `tree` `{nodes: [{id, parent, kind, text, tool}], leaf}`, without the entries that no user cares for. With `go: <id>` it moves: a `branch` entry `{from, summary}` whose `parent` is the target becomes the last entry, so the log is still only appended to, and a resume finds the place. A prompt of the user moves to its parent and comes back as `draft`. With `summarize` the provider first sums up what is left, and the summary stands in the derived history as a user message. The `branch` event gives extensions the new history and their records there. [tree.dart](lib/src/tui/tree.dart) makes the rows.
- Everything that the model gets, the meter and the transcript come from `EventLog.path`, the active branch. The name and the prompt list of `/resume` come from the whole file.
- The `context` client message asks for what the model gets; `/context` shows it. The core answers `context` `{parts: [{title, text, tokens}], sent, meter}`: the system prompt by extension, the tools by extension, and the derived conversation by kind. The system parts are those of the running or last turn. Before the first turn (`sent: false`) the core runs only `before_turn` handlers registered with `{preview = true}`, because the others may change something, such as a memory recall. A provider can still change the form: `claude-code` adds cache breakpoints and tool changes.
- `/resume <id>` is a core command: it closes the log, opens session `<id>`, continues on its last `model` entry, appends `session_start` (`resumed: true`) and fires the `session_start` hooks. Its `session` message (`Core.info`) also holds `transcript`: the entries of the log, which the TUI replays. A start with `--continue` or `--resume` gives the same. An unknown id is an `error`; the session stays.
- The `sessions` client message asks for the sessions of the working directory. The core answers `sessions` `{sessions: [{id, label, ts}]}`, the one used last first, without the current session. The label is the session name, else the first prompt; a session with neither is left out. The TUI `/resume` shows them in a [Picker](lib/src/tui/picker.dart). The TUI `/model` sends `models` and shows `provider/model` items in a Picker; a selection sends `model`.
- The `commands` client message asks for the commands. The core answers `commands` `{commands: [{name, description, inline}]}`: the core commands and the `den.command` ones, sorted by name, without the `/`; a command with no description has no such field. The TUI sends it when the word at the cursor starts with `/` and shows the matches in a popup under the input. Inside a text it shows only commands registered with `inline = true`, because the others work only at the start.
- `--resume <id|path>` opens a session; `--continue` opens the session of the working directory that was used last: the one with the latest prompt or name. One that was only opened does not count. Two paths are the same directory when their absolute forms are, on Windows without case (`isSameDirectory` in [confine.dart](lib/src/core/confine.dart)); symlinks are not resolved. A cut line is skipped with a warning.
- [history.dart](lib/src/core/history.dart) derives the model history: the path from the root to the last entry, with each `compact` entry in place of its range. Compactions nest.
- A client starts with the client message `{type: session}`; the TUI and `den -p` do so too. The core answers with the `session` message (`Core.info`), which it also sends when another session or branch opens. It gives a client the `cwd`, the git `branch` (null outside git), the `model`, the thinking `level`, the `levels` in Shift+Tab order and the session `name` (null until `/name`). The core reads the branch from `.git/HEAD`, also through the `gitdir:` file of a worktree, so it needs no git binary. The sidebar of the TUI shows them, or the last line.
- The transcript of the TUI shows no `/command`, only its result, as in pi: a grey hint, which replaces the hint right before it. A list of another command stays. `/compact` and `/reload` show a spinner while they run.
- The unsent prompt is TUI state, because no extension can read the input: [prompt_draft.dart](lib/src/tui/prompt_draft.dart) saves it 300 ms after the typing pauses, and on a quit or a signal, to `<data-dir>/drafts/<key>.txt`, with the key of the prompt history. An empty input removes the file at once, unless it has the text of another den. The time of the file is that of the edit, so a save that waits does not replace a later text of another den. The next den in the directory puts it back.
- The prompt history is TUI state, not core state: the TUI appends each sent prompt or command to [prompt_history.dart](lib/src/tui/prompt_history.dart). Up on the top line of the input shows the previous prompt, Down on the bottom line the next one, then the draft.
- [meter.dart](lib/src/core/meter.dart) takes the usage of the last reply and adds about one token per 4 characters for later entries. After a compaction it estimates the whole history, corrected by the last usage: the system prompt and the tools count, and code takes more tokens than plain text.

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

[extensions/http-providers/init.lua](extensions/http-providers/init.lua) reads `~/.den/providers.json` while it loads ([sample](docs/examples/providers.json)). The format is a subset of pi's `models.json`: `providers.<name>` with `api`, `baseUrl`, `apiKey`, `headers` and `models`. Each entry registers one provider, an **endpoint**.

- A missing file adds no providers. A file that does not parse shows in the status item `http-providers`.
- pi's `models.json` (in `$PI_CODING_AGENT_DIR`, else `~/.pi/agent`) is read too, unless the file has `"pi": false` ([ADR 0006](docs/adr/0006-read-pi-provider-config.md)). An entry in both files is merged field by field, den's winning. A pi-only entry without `baseUrl` or a supported `api` is skipped quietly. An entry without `api` takes its first model's. The key comes from pi's `auth.json` first (`key`, or an unexpired `access`), then `apiKey`. Values from pi's file may also be `${NAME}` or literal.
- An entry with an unsupported `api`, a bad `baseUrl` or a literal `apiKey` still registers; its first use fails with a clear error. Supported: `openai-completions`, `anthropic-messages`.
- `apiKey` and `headers` values take `$NAME` (an environment variable) or `!command` (its trimmed stdout; `sh -c`, `cmd.exe /c` on Windows). Headers can also be literal. The key resolves on first use and stays in memory; every error message has each resolved value replaced with `[redacted]`.
- `models`: the entry's `models` list (`id`, `name`, `contextWindow`, `reasoning`, `maxTokens`, `input`), else `GET <baseUrl>/models` (`data[].id`, window from `context_window`, `context_length` or `max_model_len`). `"type": "classifier"` models are skipped. Without `--model`, a turn uses the first model.
- Each API is one table `{list, stream}` in `apis`; key handling, the model list, SSE and errors are shared.
- `openai-completions`: `POST <baseUrl>/chat/completions` with `stream: true` and `include_usage`. Tool calls stream as argument fragments and are emitted at the end. Usage maps `prompt_tokens - cached_tokens` to `input` and `cached_tokens` to `cache_read`. A model with `reasoning: true` gets `reasoning_effort` from the thinking level (`xhigh` sends `high`, `off` sends none); `reasoning_content` deltas become thinking.
- Each API is `{list, stream}` plus optional `auth(key)` (default `authorization: Bearer <key>`) and default `headers`; an entry header of the same name wins.
- `anthropic-messages`: `POST <baseUrl>/v1/messages` (pi's `baseUrl` has no `/v1`) with `x-api-key`, `anthropic-version: 2023-06-01` and `stream: true`. `max_tokens` is the model's `maxTokens`, else 32000. The list is `GET <baseUrl>/v1/models` (`display_name`, window from `max_input_tokens`, `reasoning` when adaptive thinking is supported). Tool results go into user messages. Usage maps `input_tokens`, `cache_read_input_tokens` and `cache_creation_input_tokens`. It collects a reply with the same module as `claude-code`, `extensions/lib/claude_messages.lua`; the cache breakpoints, the thinking levels and the errors are its own.
  - Caching (ADR 0003 goal): two `cache_control` breakpoints, on the system block (it covers the tools) and on the last block of the last message. Each call writes only the new tail and reads the rest.
  - Thinking: a model with `reasoning: true` gets `output_config.effort` from the level (`minimal` and `low` send `low`, `xhigh` sends `xhigh`) and `thinking: {type: adaptive, display: summarized}`. `off` sends effort `low` and no `thinking` field, because Claude 5 models reject `disabled`. Other models get neither.
  - Signed thinking: the native content of each reply with thinking stays in memory and in the records, by endpoint and by projection (text and tool calls). A den message replays it only on the same endpoint and model while the projection matches; else it replays den's neutral content. A new session or a switch to another provider drops it (ADR 0005). The derived history stays neutral.
- A non-200 answer fails the turn with `upstream status <code>: <error.message>`.

The tests use [test/support/fake_openai.dart](test/support/fake_openai.dart) and [test/support/fake_anthropic.dart](test/support/fake_anthropic.dart).

## The hindsight extension

[extensions/hindsight/init.lua](extensions/hindsight/init.lua) gives memory over the Hindsight HTTP API. It reads `~/.hindsight/coding-agent.json` (or `$HINDSIGHT_CONFIG`). Without a config it does nothing. With `requireGitRepo: true` it also does nothing outside a git repository, so a scratch directory gets no bank.

- `session_start`: in daemon mode it starts the daemon with `uvx` when `/health` fails. The start and the wait for `/health` share one limit of 30 s (`DEN_HINDSIGHT_READY_TIMEOUT_MS` replaces it).
- `before_turn`: autoInject (`pages`, `recall`, `reflect` or `none`) once per session, plus the page roster on a cadence. The text stays the same bytes across turns, so the prompt cache holds.
- `stop`: retains the whole session as one document (`document_id` = session id).
- Tools: `hindsight_search_pages`, `hindsight_list_pages`, `hindsight_read_page`, `hindsight_reflect`, and the write tools `hindsight_capture_initiative` and `hindsight_ingest_document`.
- A new initiative page refreshes on `pageTriggerCron` (default `H * * * *`). The API rejects Jenkins' `H`, so each `H` or `H(lo-hi)` field becomes a number hashed from the bank and page name, as the coding-agent client does (with FNV-1a, not its SHA-256).
- A failure shows in the status item `hindsight`. Memory never blocks a turn.
- In the TUI, the status item also tells what memory did: `recalling…` and `10 recalled` (once per session), `saving…` and `saved` (after each turn), and `2 queued` for the operations that wait on the server. The server makes memories later, with a model of its own: when a waiting operation has an error, the item turns orange and names it (`server stuck: Rate limit exceeded`). One task follows the queue from every 15 s to every 10 minutes until it is empty. `/hindsight` shows the bank, the queue, the last new memory and the whole error. `/hindsight refresh` refreshes the paused pages of all banks, and `/hindsight refresh all` each page of this bank.
- In the TUI, the status item also counts the paused pages of all banks (`● Hindsight · 5 paused`), as in pi: `paused_mental_models` of `GET /banks/<bank>/stats`, read in tasks at `session_start` and after each turn. The server pauses a page after a failed refresh. A server that does not answer at the start shows as a problem; a retain that works clears a problem.

## The daily-use extensions

- **bash jobs** ([extensions/bash/init.lua](extensions/bash/init.lua)): `background` starts the process outside the turn, so a cancel does not kill it; `/reload` and the exit do. A `den.task` collects the output. The end of a job sends a prompt with the job number and the exit code, but no output: only tool results pass through `redact`. The output of a running job stops at its last complete line, so `redact` never gets half a secret. After `/new` a job runs on, without that prompt. The status item `bash` shows the running jobs, and `/jobs` lists them all. `den -p` refuses background jobs, because it exits at the end of the turn.
- **changes** ([extensions/changes/init.lua](extensions/changes/init.lua)): runs `git status` and `git diff HEAD --numstat` in a `den.task` at the session start, after each tool call and after each turn; calls during a run start one more run, not many. It takes no optional lock and turns off `core.fsmonitor`, external diffs and text converters, which run programs that the repository names.
- **skills** ([extensions/skills/init.lua](extensions/skills/init.lua)): reads each `<place>/<name>/SKILL.md` once per load. Places in order, the first skill of a name wins: `.agents/skills` from the working directory up to the repository root, `~/.den/skills`, `skills` in pi's agent directory, `~/.agents/skills`. A `-<path>` entry in `skills` of pi's `settings.json` turns off the global skill at that path, never one of the project. `/skill:<name>` inside a prompt adds the instructions after the text (a `prompt` handler).
- **web** ([extensions/web/init.lua](extensions/web/init.lua)): the option `service` is `off` (`fetch` reads pages directly, no `search`), `exa`, or `custom` with the option `url`. The key is the secret `key`, else `$WEB_API_KEY`. It reads nothing of pi or 9router. A status item says what is missing. When the service fails, `fetch` reads the page directly.
- **mcp** ([extensions/mcp/init.lua](extensions/mcp/init.lua), [ADR 0009](docs/adr/0009-mcp-servers.md)): connects in tasks from `session_start`; `before_turn` waits up to 10 s for servers that still start. A stdio server is a `background` process, so a cancel stops the call and not the server. One that stopped starts again at the next call; den never repeats a call that was running. `shutdown` closes the input of each server and waits 500 ms.
- **agents** ([extensions/agents/init.lua](extensions/agents/init.lua), [ADR 0011](docs/adr/0011-subagents.md)): `delegate` starts `den -p` with `--tools`, `--level`, `--session-dir <data dir>/agents` and `--disable agents`. In the TUI a `den.task` waits for the end and sends the report as a prompt; a headless run waits in the call. Agent files: `~/.den/agents`, then `agents` in pi's agent directory. The status item `agents` shows what runs; `/agents` lists the runs and `/agents stop <number>` ends one. After `/new`, a report is dropped.
- **clipboard** ([extensions/clipboard/init.lua](extensions/clipboard/init.lua)): on Alt+V a clipboard program writes a PNG to `<data-dir>/clipboard/`, and `[Image #<n>] ` goes into the input. A `prompt` handler adds the path of each image the prompt still names, and the model uses `read`. The numbers live until `/reload` or the exit.
- **session-rename** ([extensions/session-rename/init.lua](extensions/session-rename/init.lua), [ADR 0016](docs/adr/0016-automatic-session-names.md)): in the TUI, `before_turn` of a session without a name starts `den -p` in a `den.task`, with `--tools ""`, the options `model` and `level`, and `--session-dir <data dir>/session-rename`. The answer goes to `den.name`. A failure shows once per session, and the next prompt tries again.

## The herdr extension

[extensions/herdr/init.lua](extensions/herdr/init.lua) reports den to [herdr](https://herdr.dev) through `"$HERDR_BIN_PATH" pane report-agent` and `release-agent`, as herdr's "add herdr support" guide describes. It runs only with `HERDR_ENV=1`, `HERDR_PANE_ID` and `HERDR_BIN_PATH` set, and only in the TUI (`session_start` has `interactive`; `den -p` reports nothing).

- `session_start`: `idle` with `--agent-session-id <id> -- den [--data-dir <dir>] -r <id>`, so herdr reopens the session after a restart. `--data-dir` is there when it is not `~/.den` (`session_start` has `data_dir`). The first word is `den`, so the restored pane runs the `den` on its PATH. `/new` and `/resume` report the new session.
- `before_turn`: `working`; `stop`: `idle`, after a failed turn too.
- `shutdown`: `release-agent`, waited for. The core gives `shutdown` handlers 3 s (`shutdownTimeout`).
- `--seq` is a millisecond timestamp, bumped when two reports share one. Reports run in the background; failures are ignored.

## Messages between agents

[extensions/agent-messages/init.lua](extensions/agent-messages/init.lua) adds the tool `message_agent` in a terminal of herdr-core, in the TUI only ([ADR 0013](docs/adr/0013-messages-between-agents.md)).

- `list` shows the other terminals whose program reports a status. `send` finds one by address, session id, tab, folder or title, and pastes the message with `herdr-core send`.
- A new message goes only to an agent that is `idle` or `done`. `reply: true` also reaches a busy one, but only the agent that messaged last.
- The text is pi's wire format: `[agent message from t7, folder (session id). …]`, then the message. The `prompt` handler reads it, also inside `<hc from="t7">…</hc>`, and `hc send` texts and notes of herdr-core without it. It returns `received = true`, so clients show a block of its own and not a prompt of the user, and the text tells the model that it is not from the user.

## Program status

[program_status.dart](lib/src/tui/program_status.dart) tells the terminal what den does. It uses open escape sequences, so any terminal app can read them; the Herdr GUI (`herdr-app` with `herdr-core`, a different program from the herdr above) does. Only the TUI sends them. It is part of the TUI and not an extension, because the TUI owns the terminal.

- Title (OSC 2): `den - <session name> - <folder>`.
- State ([OSC 7501](https://www.superlogical.com/rex/docs/build/program-status)), `app=den`: `idle` at the start and after a cancel, `working` during a turn or `/compact`, `done` after a turn, `error` after a failed one. The message is the session name or the first line of the error, never a prompt or a reply. den sends it without asking for support: a terminal must ignore an unknown sequence.
- Resume command ([OSC 7577](https://control-codes.page/proposals/osc-7577/)): `den [--data-dir <dir>] [-e <dir>] [--disable <name>] -r <id>`, signed with `OSC7577_TOKEN`; without that variable den sends none. `/new` and `/resume` replace it.
- A quit clears all three. SIGTERM and SIGHUP do not, so the terminal can reopen the session after a reboot.
- A shell profile that replaces the shell (Lig) loses the resume command. So the `herdr` extension ([extensions/herdr/init.lua](extensions/herdr/init.lua), `record_tab`) also writes `{version, agent: "den", scope, session, file, cwd, owner}` to the label `settings.pi-resume` of the terminal, with `herdr-core label` (`DEN_HERDR_CORE_BIN` replaces the binary). Matteo's shell profile reads it, as it does for pi and Claude Code. It runs only in the TUI, in a kept terminal in a GUI tab, on Linux and macOS, and not in tmux or under pi. The `shutdown` event has a `reason`: only `quit` removes the record; `signal` and `reload` keep it.
- `den.proc` removes `OSC7577_TOKEN` from the environment of every child process.

## The look

The TUI has one look of its own ([ADR 0018](docs/adr/0018-a-look-of-its-own.md)); extensions add status items and widgets, and change parts of the look. The core only checks and forwards the data; the TUI renders it.

- `den.ui.status(id, text, {position, color})`: the item stands at the bottom of the sidebar, or at the `left` or `right` of the last line, without the id, so the text names itself. `color` colors the item. The `session` message has the colors as `status_colors`.
- `den.ui.style(table)`: sections `prompt` {background, color} (the band of each sent prompt), `code` {color} (the text of code blocks), `reply` {time, color} (the `HH:MM · 1.2s` line after each turn; `time = false` hides it) and `tool` {background, color} (the band of each tool group and its summary). Each call replaces the sections it names. The core refuses unknown sections, fields and values with an error.
- The core sends `style` `{style}` with every section set so far; the `session` message has `style` too. A section that was never set keeps the look of den.
- A color of an extension is `#rrggbb` or one of the names in [colors.dart](lib/src/core/colors.dart), which the theme of the client fills in ([ADR 0019](docs/adr/0019-themes.md)). The core keeps only the name of the theme, the option `theme`: the `session` message has it, and `theme` {theme} follows a change. In the TUI, take colors from `Palette`, never from `Colors`.
- `den.ui.widget(id, widget)` ([ADR 0017](docs/adr/0017-widgets.md)): the core checks the table, removes control characters and sends `widget` `{id, widget}`, with the id as `<extension>/<id>`; the `session` message has all as `widgets`. `/reload` removes them. The client message `widgets` `{set: [{id, visible}]}` saves their order and visibility under `widgets` in `settings.json`; the core answers `widget_places`, and the `session` message has it too.
- The TUI builds its screen in a `LayoutBuilder`, because the width decides between the sidebar and the summary row. Nocterm unmounts what a `LayoutBuilder` drops only in the next frame, so the TUI calls `finalizeTree` after each frame; without it, the timer of a dropped spinner hits an inactive element.
- The `meter` event gives extensions `{used, limit}` after `session_start` and `branch`, and with each `meter` message.
- While an extension loads, only `den.env`, `den.fs`, `den.http`, `den.proc`, `den.http.open`, `den.http.serve`, `den.setting`, `den.platform`, `den.executable`, `den.cwd`, `den.date`, `den.now` and the registrations (`den.tool`, `den.on` and so on) serve it (capabilities still apply); the others wait for the core, so a look extension calls `den.ui.style` in `session_start`. The `session_start` payload has `provider`, `model` and `level`.
- `den -p` prints the status items to stderr.

## Tests of extensions

`den test <directory>` runs each `*_test.lua` under `test/` of an extension, or of every extension of a collection. The other Lua files in `test/` are helpers, which a test loads as `require("test.<name>")`. A normal den loads nothing from `test/`.

1. den runs the file once to find its tests. No session runs then, so the top of the file can use only what works while an extension loads.
2. For each test, den makes a temp directory with a home, a working directory and a data directory (`~/.den`), and writes the files and settings that the test names.
3. It starts a core there with the extension and `echo`, and without the other bundled extensions. The environment has only `HOME`, `USERPROFILE`, `TMPDIR`, `DEN_ECHO_SCRIPT` and what the test sets. Child processes also get `PATH` and the few others that every process needs.
4. It runs the file again in a Lua state of its own, with [test.lua](lib/src/lua/test.lua) as the main chunk, and then the test with that name. This state has the modules, the capabilities and the limits of the extension, but shares no data with it.
5. `den.test` sends `test.*` requests. [extension_tests.dart](lib/src/extension_tests.dart) serves them with the registry and the client protocol of the core. Any other request goes through the usual gate. An extension in a normal den has no `test.*` functions.

What a test file registers itself, such as a tool with `den.tool`, stands beside the extension until `/reload`. So a test can bring the tool whose output a `tool_output` handler changes.

A test fails with an error, or after 30 s (its option `timeout`). den exits with 1 when a test fails or when there is none. The tests of the den modules are in [test/den_modules/](test/den_modules/); `dart test` runs them.

## Build and bundling

- [hook/build.dart](hook/build.dart) compiles `vendor/lua-5.4.9/src` and [native/den_shim.c](native/den_shim.c) into one library, `den_lua`. `dart test`, `dart run` and `dart build cli` run the hook. No system Lua is used.
- [tool/bundle.dart](tool/bundle.dart) embeds `prelude.lua`, `test.lua`, the den modules and the collection of bundled extensions, `extensions/`, into [lib/src/bundled.g.dart](lib/src/bundled.g.dart). It takes the extensions that `extensions/collection.json` names, their modules, and the modules that they share in `extensions/lib/`. The binary is self-contained. The tool formats its output.
- `test/bundle_test.dart` fails when `bundled.g.dart` is out of date.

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
- Clients know the core only through the client protocol. A new message or field is defined in `protocol.dart`.
- A wrong client message, or queued work that fails, gives an `error`; the work after it still runs.
- `den.http.serve` binds only to 127.0.0.1 and uses a random path prefix.
- Tokens and auth headers never reach the event log, a status item, an error, a message to a client or a file, except `<data dir>/auth.json`, which only the user can read ([ADR 0012](docs/adr/0012-secrets-in-auth-json.md)).
- A signal leaves no child process behind (see "Signals").
- No child process gets `OSC7577_TOKEN`; with it, a command could register what the terminal runs after a restart.
- A cancel kills every process the turn started, with its children, except `background` ones. The exit of den kills all.
- Image bytes never enter a Lua state, the event log or a client message.
- `lib/src/bundled.g.dart` matches `prelude.lua`, `lib/src/lua/den/` and `extensions/`.
- Linux, macOS and Windows all work.
