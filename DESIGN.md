# den: design

`den` is a minimal agent harness: a room where an agent works. The core supplies the room. Extensions supply everything the agent uses in it.

Status: milestone 1 passed on 2026-12-12: den ran a real task in another repository (unit tests for a shell script) through the TUI, the `claude-code` provider and Hindsight. Its follow-ups #21, #24 and #25 are done. Milestone 2 (the TUI) is done too: Matteo closed it on 2027-01-02. No further milestone is planned. New work comes from what the daily use of den shows, as GitHub issues.

## Why den exists

- Pi is minimal and fits daily use. Its direction is the problem: upstream now promotes its own Radius provider.
- Pi-Bolt fixed the startup speed of Pi. Speed is not the reason for den.
- Maki failed as a replacement because the Pi setup (41 packages, Hindsight) was too large to port.
- den is both a daily driver and a learning project. A fork teaches little, because most things already work.
- One user: Matteo. Daily maintenance is acceptable.
- Pi-Bolt 1.4.1 (Pi 1.9.0) stays pinned as the fallback until den is ready.

## Principles

1. **The core is a room.** It has no provider, no tools and no UI logic of its own.
2. **Everything is an extension.** This includes bash, read, edit and write, as in maki.
3. **Freehand over prescription.** Follow [Microsoft FreeHand](https://microsoft.github.io/FreeHand/): a short prompt, a shell, and the model decides the workflow.
4. **Reliability over speed.** The model turn takes seconds. A millisecond of extension overhead does not matter.

## Platforms

Linux and macOS are first class. Windows is supported.

## Architecture

| Part | Language | Role |
|---|---|---|
| Core | Dart, AOT-compiled | Agent loop, event log, meter, default compaction, extension host |
| TUI | Dart + [Nocterm](https://nocterm.dev/) | First client. Same binary as the core. |
| Editors | `den acp` | den as an agent in the panel of an editor, over ACP ([ADR 0042](docs/adr/0042-den-in-an-editor.md)). Same binary as the core. |
| GUI (later) | Flutter | Another client. Uses the same protocol. |
| Extensions | Lua (main), any language (process) | Tools, providers, hooks, UI points |

- The core runs headless. The TUI talks to it through the client protocol over an in-memory stream.
- `den` starts the core and the TUI in one process.
- `den serve` (planned, no date) exposes the same protocol on a socket for other clients.

## Extensions

A compiled Dart binary cannot load Dart code at runtime ([dart-lang/sdk#50406](https://github.com/dart-lang/sdk/issues/50406)). Extensions therefore use one of two transports:

1. **Lua, in-process.** Real Lua 5.4 through FFI. This is the default way to write an extension. Milestone 0 proved it ([ADR 0001](docs/adr/0001-lua-extensions-gated-by-spike.md)).
2. **Process, JSON-RPC over stdio (planned, no date).** For code in other languages. Same pattern as LSP and MCP.

Both transports use the same extension API.

### Lua API, version 1

| API | Pi equivalent | Uses in Matteo's Pi packages |
|---|---|---|
| `den.tool(...)` | `registerTool` | 13 |
| `call.run(...)` in a tool | calls of codemode | new |
| `den.command(...)` | `registerCommand` | 21 |
| `den.on(event, fn)` | `pi.on` | 115 |
| `den.emit` / `den.on("ext:<name>")` (planned) | `pi.events` | 26 |
| `den.provider(...)` | `registerProvider` | 3 |
| `den.prompt(...)` | `sendUserMessage` | new |
| `den.session.open(...)` | `ctx.newSession` | new |
| `den.sessions.*` | files of pi-session-retention | new |
| `den.ui.status(...)` | status items | new |
| `den.ui.style(...)` | themes, look extensions | new |
| `den.ui.widget(...)` | panels of pi-atelier | new |
| `den.ui.message(...)` (planned) | `registerMessageRenderer` | 5 |
| `den.ui.loaded(...)` | the start screen | new |
| `den.key(...)` | `registerShortcut` | 9 |
| `den.ui.insert(...)` | `ctx.ui.pasteToEditor` | new |
| `den.ui.form(...)` | `ctx.ui.custom` of pi-agent-ask | new |
| `den.ui.image(...)` | the tool `present` of pi-present | new |
| `den.setting(...)` | settings of packages | new |
| `den.record(...)` | `pi.appendEntry` | new |
| `den.name(...)` | `pi.setSessionName` | new |

- Events: the enum `Event` in [hooks.dart](lib/src/core/hooks.dart) has them all, and [docs/extensions.md](docs/extensions.md) says what each is for.
  - The system prompt stays the same in a session, so the prompt cache holds. A `before_turn` handler returns a text for it, or several titled parts that `/context` shows apart, and text that can change as `{message = text}`: the model gets it after the prompt of that turn, and the user sees it in `/context` ([ADR 0024](docs/adr/0024-stable-system-prompt.md)).
  - A `tool_call` handler that returns `{block = "reason"}` blocks the call: the tool does not run and the model gets an error result with the reason. The first block wins. With `block_on_error`, a handler that fails blocks the call too.
  - A `tool_result` handler that returns a table `{content, is_error}` replaces the result, but keeps its images; later handlers see the replacement.
- A tool can call other tools with `call.run`, which needs the capability `tools`. Handlers and `--tools` count as for a call of the model, and the model gets only what the calling tool returns ([ADR 0040](docs/adr/0040-an-extension-calls-a-tool.md)).
- A tool can be **deferred**: the request leaves it out while the model has a tool that finds and calls such tools, as `codemode` of den-extensions does. `mcp` defers the tools of its servers and names each server in the system prompt ([ADR 0040](docs/adr/0040-an-extension-calls-a-tool.md)).
- An extension gives the words and the subject of its tool, so that its calls read as those of den do. It can also make the tool top level, and let the results of its calls start open. These facts are data for the clients, and the model never gets them ([ADR 0045](docs/adr/0045-facts-about-a-tool.md)).
- Host functions: the [capabilities table](ARCHITECTURE.md#capabilities) lists all, with the capability each needs. [ADR 0007](docs/adr/0007-host-functions-for-daily-extensions.md) gives the reasons for the newer ones.
- Each extension declares the capabilities it needs. The core grants nothing else. For an extension from git, the user approves them first ([ADR 0008](docs/adr/0008-extension-settings-and-installs.md)). A directory that the user puts into `~/.den/extensions`, or names in `settings.json`, loads without a question ([ADR 0028](docs/adr/0028-extensions-without-an-install.md)).
- An extension can have several Lua files and loads them with `require`. den ships a few modules for every extension: `den.paths`, `den.sse`, `den.frontmatter`, `den.text` and `den.mask`. A collection is a directory with several extensions and the modules they share ([ADR 0021](docs/adr/0021-extension-modules-and-collections.md)).
- `den new <name>` makes an extension with a tool, a test and the types for editors. In the root of a collection, the types go there. It refuses the name of a bundled extension and a name that Windows reserves, and never changes a file that exists.
- `den test <directory>` runs the Lua tests of an extension with the den binary alone: no Dart, no model, no data of the user. A test calls a tool, sends an event or runs a command. den does not test the screen for extensions.
- [docs/extensions.md](docs/extensions.md) is the guide for authors. It and the types for the Lua language server name every `den.*` function; a test compares them with the code.
- An extension that is not bundled can have a `version` in `extension.json` and a `CHANGELOG.md`. After an update, the TUI shows what changed, as for den itself. `/changelog` shows all releases of den, `/changelog <name>` those of an extension ([ADR 0020](docs/adr/0020-changelogs.md)).
- A command declares its argument or its subcommands, with descriptions and choices. den completes them, refuses the rest and explains a mistake, so an extension has no parser ([ADR 0034](docs/adr/0034-declared-arguments.md)). The commands of den do the same.
- A command can return a list with actions as data. den draws it as its own menus: typing filters, and a key runs an action on the marked row ([ADR 0034](docs/adr/0034-declared-arguments.md)).
- An extension asks the user with a form, which is data too ([ADR 0039](docs/adr/0039-forms.md)). `den -p` and an editor (`den acp`) have no forms, and an extension knows that when it registers its tools.
- A command can open a new session with a model, a thinking level, a parent and a first prompt ([ADR 0037](docs/adr/0037-open-a-session.md)).
- The core moves groups of old sessions to a trash, restores and deletes them, and knows which ones are open in any den. An extension with the capability `sessions` decides which and when: `session-cleanup` of den-extensions ([ADR 0044](docs/adr/0044-cleanup-of-sessions.md)).
- Custom TUI overlays are out of version 1: an extension gives data, and the client draws it.

### Bundled extensions

den bundles what a new den needs to work without the network, and all of it is on. The hidden `echo` plays a script, for the tests of den and of extensions. The other extensions of den are in the collection [den-extensions](https://github.com/saifymatteo/den-extensions) ([ADR 0022](docs/adr/0022-den-extensions-repository.md)). After the update, den shows the install command for each of them that was on, and installs nothing itself.

- `bash`, `read`, `edit`, `write`: Lua scripts on top of the host functions. If `edit` is hard to write in Lua, the API is wrong. `bash` also runs background jobs: a widget and a status item show them, `/jobs` lists them with a key for the output and one to stop, and a prompt tells the model when one ends. `read` also shows images.
- `context`: tells the model the date, in a message when it is new, and adds the working directory, platform and the instructions to the system prompt: the global `AGENTS.md` (or `CLAUDE.md`) of `~/.den`, else of `~/.agents`, then those of the parent directories and of the working directory. It also names the directory of the guides that den ships, so the agent can change den for its user ([ADR 0030](docs/adr/0030-docs-for-the-agent.md)).
- `skills`: lists [Agent Skills](https://agentskills.io) in the system prompt and adds `/skill:<name>` for each, which also works inside a prompt. It reads the skills of the project, then those of `~/.den` and `~/.agents`. An option turns off global skills by name ([ADR 0023](docs/adr/0023-no-files-of-other-harnesses.md)).
- `mcp`: the tools of MCP servers, from `~/.den/mcp.json` ([ADR 0009](docs/adr/0009-mcp-servers.md)). With `codemode`, the model gets one line for each server in place of its tools, except for a server with `"direct": true`. `/mcp` lists the servers, and a key turns one on or off or restarts it.
- `clipboard`: Alt+V puts the image on the clipboard into the prompt as `[Image #1]`, as often as needed.

## Sessions

Follow [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/session.md):

- A session is an append-only JSONL event log.
- Each entry has an `id` and a `parent`, so branching and rewinding work.
- The core derives the model history from the log. The log is never rewritten.
- zstd compression can come later.

## Context management

Context management is part of the core: it manages the size of the room.

- **Meter:** the core counts tokens against the context window of the model.
- **Default compaction:** the core asks the current model for a summary, as Claude Code and Pi do.
- Compaction appends a `compact` event. The event replaces a range in the derived history. Nothing is deleted.
- The `before_compact` hook lets an extension replace the default, without a call of the model ([ADR 0031](docs/adr/0031-compaction-by-extensions.md)). The `compact` hook changes the summary.
- Deterministic compaction (as in [pi-blackhole](https://github.com/k0valik/pi-blackhole), without its memory workers) is an extension: `checkpact` of den-extensions.

## Milestones

### Milestone 0: Lua spike

A throwaway test in `spike/lua-ffi/`. It is deleted when done. It must prove all of these on Linux, macOS and Windows:

1. A compiled Dart binary loads Lua 5.4 through FFI.
2. A Lua error is reported and does not crash the core.
3. An endless Lua loop is stopped by an instruction limit.
4. Lua calls an async Dart host function (start a process) and gets the result.
5. One call from Dart into Lua costs microseconds.

If any check fails, extensions use the process transport only.

### Milestone 1: first real task

Done when all of these work:

- Core and TUI.
- The 4 bundled tools.
- The `claude -p` provider extension: it uses the Claude subscription through `claude -p --output-format stream-json`.
- The Hindsight extension (Lua, HTTP): recall before each turn, retain on stop, reflect as a tool, start the daemon if it is not running. The API is in `~/.hindsight/coding-agents/dist/codex-hook.js`.
- The event log, the meter and the default compaction.

Then run one real task in another repository with den.

### Milestone 2: daily driver TUI

Scope: the TUI and the APIs it needs. `den serve`, the process transport and `den.emit` are not part of it.

Done when Matteo uses den instead of pi for one full working day, with no switch to pi. Each switch to pi becomes an issue. Then the day starts again.

#### The look

den has one look of its own ([ADR 0018](docs/adr/0018-a-look-of-its-own.md), [ADR 0026](docs/adr/0026-a-lively-look.md)). `tool/look-demo.sh` shows it on a scripted session.

- **Sidebar**, from 120 columns: 40 columns at the right, as high as the screen. The **info** is at its top: the session name, the place and the branch, the model and the thinking level, the context, then the widgets. The **statuses** are at its bottom and always show. It has no background. Ctrl+P hides it.
- **Motion**: while the agent works, a light runs along the rule above the input, and it flashes at the end of a turn. Bars slide to a new value. At rest nothing moves. The option `motion` is `full` (the default), `calm` or `off`; `/widgets` has it too.
- **Room**: a picture in half blocks at the top of the sidebar, on a screen of 26 rows or more. Its lamp is on while the agent works. It is an item, so `/widgets` hides it.
- The option `icons` puts icons of a nerd font into the line under the input. It is off, because a terminal cannot tell whether its font has them.
- **Items**: each fact of the sidebar is one. `/widgets` shows, hides and orders them, also those of den. An item stays in its part, and the parts are the headings of `/widgets`: `Info`, `Status` and `Above the input`. Under `Look` it has the motion and the icons.
- **Themes** ([ADR 0019](docs/adr/0019-themes.md)): `/theme` lists them and shows the marked one at once. A file `~/.den/themes/<name>.json` adds one. The background of the screen and the text of replies stay those of the terminal.
- **Line under the input**, on a narrower screen or with the sidebar hidden: the items in short, such as `folder · branch`, `model • level`, the context (a bar, orange from 50%, red from 70%) and the summary of each widget. The first item is at the left, the others at the right end. Items that do not fit are left out from the end; a status that tells of a problem goes first.
- A prompt of the user, a message of an extension to the model and a group of tool calls are tinted **bands** over the whole width of the transcript, with a bar at the left and a blank row above and below. Each kind has its own colors. What the model says has no band.
- A message of an extension is a skill, the end of a job or the report of a subagent: `▸ skill grilling`. A click or Ctrl+O shows its text, rendered when it is markdown ([ADR 0025](docs/adr/0025-colors-in-blocks.md)). When the text starts with exactly the title, the open text leaves the title out, with the punctuation and the blank space after it. `copy text` gives the whole text.
- **Copy buttons** have one look, `── copy text ──`, at the top right of what they copy. The label names what it copies: `copy code`, `copy table`, `copy text`, `copy list`, `copy heading`, `copy quote`, `copy prompt`, or `copy reply` for the whole reply. Those of a code block and a table always show. Those of any other block of a reply, a prompt, a message of an extension, a tool group and a call show under the mouse, in the blank row above the text, or in the line above a row of a tool group. A clicked button shows a `✓`.
- A thin thumb at the right edge of the transcript shows how much there is and where the screen is. It shows only when not all fits. The last row above the input is blank.
- A code block has a line above with its language and its button, and a line below. It has no sides, so a selection of the terminal gets only the code.
- A table is a grid with a line between the rows; long cells wrap. The buttons `copy table` (markdown), `TSV` and `CSV` stand in its top border, so a small table gets a wider last column. A narrow screen keeps only the first of them. When the columns fit no grid, each cell gets a line of its own: `Header: cell`.
- **What loaded** ([ADR 0027](docs/adr/0027-show-what-loaded.md)): a new session starts with the version of den, then a line for each kind: context files, skills, MCP servers, extensions. A click or Ctrl+O shows all names, under the directory, file or source that they come from. It shows after `/new` and `/reload` too, but not in a session that goes on. The option `show_loaded` turns it off.
- A list that a command of an extension returns is a menu as all others. Its top line names the keys, a key runs its action on the marked row, and the list stays open and shows the new state. A text that an action gives shows as a page, as in `/context`. Its error stands under the rows.
- A form of an extension ([ADR 0039](docs/adr/0039-forms.md)) stands in place of the input, and the typed text comes back after it. Ctrl+N declines and Esc cancels, which also stops the turn; both ask for a second press when there are answers. `recommended` stands under an option and selects nothing. The keys that scroll the transcript still work. Several forms show one after another, and a form waits for an open menu.
  - Each question is a page, and a review of all answers is the last one. Tab, Shift+Tab, Left and Right go from page to page. A screen that is too narrow for the names of the pages shows `2 of 3`.
  - Up and Down move the mark. Enter takes the marked option and goes on; with several choices, Space turns an option on or off and Enter only goes on. In the review, Enter on a question goes back to it.
  - A form with one question needs no review: Enter sends the answer. Tab still opens the review, where the user can ask for an explanation.
  - A number chooses an option. It never sends the form, because one wrong key must not answer.
  - `n` writes a note to the option and `N` one to the question. The last row of each question takes an answer in the user's own words. Esc leaves the text field and keeps the text.
  - In the text field, the keys of extensions work, such as Alt+V. An image shows as the same `[Image #1]` as in the input, also in the review, and the user deletes this text to remove it. An image without a text is an answer too.
  - The preview of the marked option stands beside the options when the form has 70 columns or more, and below them on a narrower one, where the options keep at least half of the room. All options of a question share one place for it, so the form does not jump when the mark moves.
  - A text shows in a fixed grid, and only a line that is too long wraps. An image shows under its link. Where the terminal cannot draw it, or the file is gone, the text of the preview stands there.
  - `d` and `u` scroll a long preview by half of what shows, as in `less`, and so does the mouse wheel over it. The top lines name the keys only when there is something to scroll. The arrow keys move the mark, PageUp and PageDown scroll the conversation, and some terminals do not send Shift with an arrow key. So letters are left, as with `n`. In the text field they are text, and the wheel still scrolls.
  - A form stays until the core closes it. When the core refuses the answer, such as for an image that is gone, the error stands in the transcript and the user can correct the answer.
  - The top lines name the keys that work now. Rows that do not fit scroll with the mark, between `↑ more` and `↓ more`.
  - A form in the background never opens by itself, because the user can be typing. A row above the input says `a question waits for you · alt+a to answer`. Alt+A or a click opens it, and Alt+A sets it aside and keeps the answers. After one form the next one shows, until none waits. Esc cancels only the form. A form that a turn waits for shows at once, before one in the background.
  - When the input has text, no option is marked at first, and only the keys that move the mark or the page work. So the text that the user types just then answers nothing.
- An image that an extension shows ([ADR 0043](docs/adr/0043-images-in-the-transcript.md)) scrolls with the text, in Ghostty and in kitty, also inside tmux with `allow-passthrough on`. Over it stands its path, a link that opens the file. Another terminal shows only the link, and an editor the text and the path. When the file is gone, the reason follows the path.
- A compaction has a band in the colors of a tool group. While it runs, the band stands at the end of the transcript, also inside a turn: `… Compacting the context`. The result takes its place: `▸ ✓ Compacted the context: 249k → about 107k tokens`, and what the summary replaced. A click or Ctrl+O shows the summary. One that fails or is cancelled leaves no band.
- The result of a command is grey, with no sign before it. The command, such as `/hindsight`, stands over a result of several lines.
- The last line of a turn is `14:32 · 3.1s`.
- Replies render as markdown: headings without `#` (h1 underlined and bold, h2 bold, the others only in color), `- ` bullets, inline code and headings in color, one blank line between blocks, one column of left padding. A link is an OSC 8 link of the terminal and shows only its text; the URL follows it where the terminal is not known to open links, or cannot open that target. den renders it itself (`lib/src/tui/markdown.dart`), because Nocterm's `MarkdownText` cannot change bullets or spacing. Thinking text and tool output stay plain text, but a file that `read` shows has the colors of its language ([ADR 0025](docs/adr/0025-colors-in-blocks.md)).
- Thinking shows as one dim italic `Thinking...` line. A click on it, Ctrl+T or Ctrl+O shows the text.
- Tool calls in a row form one **tool group**: one line that counts the calls by kind, as pi-compact-tools does: `▸ ✓ Read 2 files, ran 1 command  $ dart test`, with the last call at the end. The sign tells whether a call runs or failed. Each call line shows its state (`✓`, `✗`, `…`), the tool and its main argument.
  - A lone call has no group line: it shows as one row, `▸ ✓ bash $ dart test`, and one click opens its output. The output stays open when a second call makes it a group.
  - A line separates the rows of a group, also the group line from the first call. None stands between a call and its output, or between inner calls.
  - Each row has a column for the fold sign and one for the state, so the signs line up. A row that hides nothing leaves the first one blank.
  - A mouse click on a group line opens or closes its call lines.
  - A mouse click on a call line opens or closes the full output of that call.
  - Ctrl+O opens or closes all groups and calls.
  - A call starts closed. The result of a top-level call starts open when its extension says so, such as the answers to a form.
  - An open group shows the calls that its line counts in call order, one step to the right. The calls at top level (see below) stand under them, at the left edge. A closed one shows those that matter at the left edge: first the failed ones with the first line of their error, then those that run.
  - The calls that a tool made itself stand under its line, one step to the right ([ADR 0040](docs/adr/0040-an-extension-calls-a-tool.md)). While the tool runs, those that run or failed always show; after its end, a click on the call shows all of them. The group counts only the calls of the model.
  - Some calls are at **top level**: they always show at the left edge, and the group line does not count them. These are the calls of a **top-level tool**, which an extension or the user chooses, and each `read` of a `SKILL.md`, as `▸ ✓ skill tdd` in the color of `/skill:tdd`. So the user sees each skill that the model uses. den itself makes no tool top level. In a closed group they stand among the failed calls, in call order; in an open one after the normal calls.
  - The sign of the group line is that of the calls it counts, and the bar is that of all calls. A group without normal calls has the band of a message of an extension, but a call that runs or failed still colors its bar.
  - The sign `▸` shows only on a block that hides something.
- The input sits between two rules, next to the sidebar: no sides, no prompt sign, no placeholder. Its text is in line with the replies. During a turn, the rule above it shows a word that changes every few seconds, and the time: `Cooking · 12s`, then `✓ done · 14s` or `✗ stopped · 14s` ([ADR 0032](docs/adr/0032-words-above-the-input.md)). It has the real text for other work, such as `Compacting the context` or `Reloading the extensions`, also when that happens inside a turn. Esc cancels.
- **Widgets** ([ADR 0017](docs/adr/0017-widgets.md)): the sidebar shows them. On a narrower screen, a click on the line under the input or Ctrl+P opens all items in a panel above the input, and Esc closes it. The panel has the info in columns, and the statuses under a line, as the sidebar. A click on a title folds a widget. A widget can replace its status item while it shows.
- Nocterm bugs, such as #23, get a workaround in den code. An upstream report or a fork is the last resort.

#### Input

The keys follow pi's keymap. `/keys` changes them: Enter on an action or a command, then the new key. They are in `~/.den/keybindings.json`, in pi's format and with pi's names, so an entry copied from pi works:

```json
{"app.session.new": "alt+n", "app.tools.expand": ["ctrl+o", "f2"], "/compact": "alt+c", "app.exit": []}
```

den does not read pi's file: it may turn off a key there that den needs. Ctrl+C, Enter, Tab and the arrow keys stay as they are.

| Key | Action |
|---|---|
| Enter | Send the prompt; during a turn, it reaches the model after the running tool calls |
| Shift+Enter, Ctrl+J | New line (Ctrl+J also works in tmux without `extended-keys`) |
| Up, Down | Move by a line on the screen; on the top or bottom line, go to the start or end of the text. Up at the start shows the earlier prompts, and Down then goes back to the later ones |
| `/` | Open a popup of the commands under the input: Up and Down move, Tab completes, Enter runs, Esc closes. After the name of a command it shows its subcommands and values; Enter completes one that still needs a value, and with no row marked it runs the command as it stands. Inside a text it offers the skills; Enter completes there |
| `@` | Open a popup of the files and directories under the working directory: Enter and Tab complete the path, and Tab on a directory shows what is in it. `@~/`, `@../` and `@/` show one directory at a time; `~` becomes the full path. The matches and their order follow pi. The prompt gets only the path; the model reads the file when it needs it |
| Esc | Cancel the running turn |
| Mouse drag | Select text of the transcript, the sidebar or the line under the input; it is copied when the button is released, and `Copied` shows for 2 seconds |
| Click on a copy button | Copy what its label names; the button then shows a `✓` |
| Mouse on a part of the transcript | Show its buttons, such as `copy text` and `copy reply`, or for tools `copy output` and `copy input` (`all …` for a group) |
| Double click | Select and copy a word; a drag from the second press selects by word |
| Ctrl+C | Copy the selected input text; with no selection, clear the input; a second Ctrl+C exits |
| Ctrl+D | Exit, when the input is empty |
| Ctrl+Left/Right, Alt+Left/Right, Alt+B/F | Move by word |
| Home, End, Ctrl+A, Ctrl+E | Go to the start and end of the line |
| Ctrl+W, Alt+Backspace, Ctrl+Backspace, Alt+D | Delete the word before or after the cursor |
| Ctrl+U, Ctrl+K | Delete to the start or end of the line |
| Alt+V | Put the image on the clipboard into the prompt, or into the text field of a form (the `clipboard` extension) |
| Shift+Tab | Next thinking level |
| Alt+Up | Take the last queued prompt back into the input, to edit it; again for the one before |
| Alt+A | Open the question of an extension that waits in the background, or set it aside |
| Alt+S | Save the draft of the prompt now |
| PageUp, PageDown | Scroll the transcript |
| Ctrl+Up, Ctrl+Down | Scroll to the prompt before or after |
| Ctrl+Home | Go to the oldest text |
| Ctrl+End | Go to the newest text; a label shows the key while the view is scrolled up |
| Ctrl+O | Open or close all that hides text: tool groups and calls, thinking, messages of extensions, summaries |
| Ctrl+T | Open or close only the thinking text |
| Ctrl+P | Show or hide the sidebar; on a narrow screen, the panel |

- den keeps the prompt history per working directory in the data dir.
- den saves the unsent prompt while you type, as Matteo's `pi-draft` does. After a quit or a crash, the next den in the same directory puts it back. `✎ draft saved` shows while it is on disk, and Alt+S saves it at once. Of two dens in one directory, the text typed last stays.
- Out of milestone 2: external editor, session finder.

#### Sessions

- `/new` starts a new session in the same working directory.
- `/resume` opens a picker of the sessions of the working directory, as a tree ([ADR 0033](docs/adr/0033-the-tree-of-resume.md)): a fork stands under its original, a subagent under the session that started it, a session that an extension opened under its parent, and the group used last comes first. `•` marks the current session. A filter gives a flat list. The label is the session name, or the first prompt. A subagent goes on as a normal session with all tools, but not while it still runs. A session that is open in another den does not open ([ADR 0041](docs/adr/0041-one-den-for-a-session.md)). The TUI replays the history of the selected session.
- `/reload` loads the extensions and `.env` again without a restart; the session goes on. The transcript keeps only the conversation, as in pi, and shows the result and the warnings of this reload: the results and errors of earlier commands go. The error of a reply that failed or was cancelled stays. A reload by `/settings` or `/extensions` does the same. A broken extension changes nothing. The core itself (Dart) needs `den update` and a restart.
- `/extensions` turns extensions on or off, for every project. `den install`, `den remove`, `den list` and `den update` manage third-party ones. The installed extensions of a git collection share one checkout and update together.
- `/settings` changes the options of den (model and thinking level of a new den, when to compact, whether `read`, `write` and `edit` stay in the working directory) and those that extensions declare ([ADR 0010](docs/adr/0010-settings-screen.md)). An option with several names shows a row for each: a checklist, or a number for each name ([ADR 0035](docs/adr/0035-options-with-names.md)). Each change is saved at once and takes effect when the user leaves the menu. Only the checklist `Top-level tools` shows its effect at once. It has every loaded tool, and the choice of the user wins over that of the extension ([ADR 0045](docs/adr/0045-facts-about-a-tool.md)). Keys and tokens go to `auth.json`.
- In every menu and list, Ctrl+D deletes the marked row after a second press, and Ctrl+X stops it ([ADR 0036](docs/adr/0036-delete-with-ctrl-d.md)).
- `schemas/` has a JSON schema for each file that a user or an author edits. A file can name it in `$schema`; den ignores that line and keeps it.
- `/widgets` orders, shows and hides the widgets, for every project: Enter shows or hides, Alt+Up and Alt+Down move.
- `/context` shows what the model gets: each part of the system prompt, such as one instruction file, the tools and the conversation, and each message of an extension at its place, with an estimate of its tokens. Enter shows the full text as rendered Markdown, and Enter again the exact text.
- `/tree` goes to another point of the session, as in pi: Enter on a prompt puts it back into the input to edit it, on another entry the session goes on after it. The branch that is left stays in the tree, and the model can get a summary of it. Ctrl+O shows more or fewer entries. `user:` and `assistant:` in colors say who wrote an entry; tools, notes and summaries are dim.
- `/fork` goes on in a copy of the session as it is now, as pi's `/clone`. pi's `/fork` starts from an earlier prompt; in den `/fork` and then `/tree` does that.
- `/name <text>` names the session. It appends a `name` entry to the event log.

#### Models and providers

- `/model` opens one picker with the models of every provider, as `provider/model`. Typing filters the list. `•` marks the current model and the word `default` the one of the option `model`, when it is not `last`. `/thinking` does the same for the levels.
- A switch applies from the next turn. It can change the provider in the middle of a session ([ADR 0005](docs/adr/0005-provider-switch-mid-session.md)). The event log records the switch, so `/resume` continues on the last model.
- **Thinking level:** `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, as in pi. Each provider maps the level to its own API. The default is `medium`. `/thinking` opens a picker of them, `/thinking high` sets one (the popup offers them too), and Shift+Tab sets the next.
- den reads `~/.den/.env` at the start (`.env` in the data dir), in the format of pi's `.env`. The variables reach extensions and every child process, bash calls included; a variable already set in the environment wins. The file is for what those commands need. Keys and tokens of den go through `/settings` into `~/.den/auth.json` ([ADR 0012](docs/adr/0012-secrets-in-auth-json.md)): the token of `claude-code` there makes `claude auth login` unnecessary. `DEN_PROVIDER` and `DEN_MODEL` work only from the real environment.
- `claude-code` stays its own extension. Its models show in `/model`.
- The bundled extension `http-providers` reads `~/.den/providers.json`:
  - Each `providers.<name>` has `api`, `baseUrl`, `apiKey`, `headers` and `models`. den reads no other file for providers ([ADR 0023](docs/adr/0023-no-files-of-other-harnesses.md)).
  - Two APIs: `openai-completions` and `anthropic-messages`. Any other `api` gives a clear error.
  - `apiKey` takes `$NAME` (an environment variable) or `!command` (the output of a command). It never takes a literal key. A key from `/settings` wins over it ([ADR 0029](docs/adr/0029-options-declared-at-load.md)).
  - The model list comes from `GET <baseUrl>/models`. A `models` list in the entry replaces it.
  - A model with `"type": "classifier"` (a decision model) loads and is skipped. den cannot run it yet.
  - The sample is `docs/examples/providers.json`, with one entry for each API.

#### Look APIs

- `den.ui.status(id, text, {position, color})`: the item stands at the bottom of the sidebar, or in the line under the input. Until the user orders the items, those with the `position` `left` (the default) come before those with `right`. `color` lets each extension color its own item, by a name that follows the theme or as `#rrggbb`; the TUI knows no item by name.
- `den.ui.style(table)`: changes parts of the look: the colors of the prompt band, of the tool band and of code, and the last line of a turn.
- `claude-code` shows the Claude usage (`Claude 5h 45% ↻2h18m · 7d 90% ↻3d4h`, with the time to each reset; orange from 75%, red from 90%) as a status item, only while it is the current provider.
- `den.ui.widget(id, {title, count, summary, rows, …})`: a widget as structured rows; the TUI places and draws it (ADR 0017).
- `den.ui.loaded(kind, names)`: what an extension loaded, for the block at the start of a session (ADR 0027).
- `den.ui.form(form)`: questions to the user; it returns the answer. With `background`, it returns at once and gives the answer to a function (ADR 0039).
- `den.ui.image(path, text)`: an image file in the transcript (ADR 0043).
- Not built: `den.ui.message`, custom renderers.

#### Terminal status

- The TUI tells the terminal its title, its state (OSC 7501) and the command that reopens the session (OSC 7577), as pi does. The Herdr GUI then lists den as an agent and reopens the session after a restart.

#### Tests

- Each feature gets a `nocterm_test` test in `test/tui_test.dart` or a new test file.
- Keys that only a real terminal sends (Shift+Enter, mouse clicks) get one manual check script, `tool/tui-check.sh`. It drives den in tmux. Run it after a change of how den reads keys or the mouse.

## Open items

- Domain: `den` is a common name. `den-ai.dev` is the candidate.
- Port order of the other Pi packages after milestone 1.
- Decision models (`den.classify`): each service has its own endpoint and request format (for example OpenAI's Decisions API and TypeSafe's Jev). den bundles no format: an extension or the config supplies each one.
