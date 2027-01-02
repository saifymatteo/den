# Changelog

What changes for a user of den. The format is [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). [CONTRIBUTING.md](CONTRIBUTING.md) says how to add to it.

## [Unreleased]

### Added

- den works in the agent panel of an editor that speaks [ACP](https://agentclientprotocol.com), such as Winc or Zed. Add a custom agent with the command `den` and the argument `acp`. Set up a provider in a terminal first. Each tool call shows what it does, its output while it runs, the images it returns and what it changes in a file. A call leads to its file. You choose the model and the thinking level in the panel, and see how full the context is. The name of the session is the title of the chat.
- `/settings` takes the API key of each provider in `providers.json`, under `http-providers`. The key stays in `~/.den/auth.json` and wins over `apiKey`. When a provider refuses a request without a key, the error says so.
- For extension authors: `den.setting(key, declaration)` declares an option while the extension loads, for one that `extension.json` cannot know.
- For extension authors: two types of options for several names. `list` is a checklist in `/settings`, and `numbers` has a number for each name. The names come from you or from den. Use them in place of a `text` with commas; den still reads the old text. For numbers of providers, the user picks models, or a group of models such as `router/cx/`, from a list.
- For extension authors: a command declares its `argument` or its `subcommands`, with descriptions and choices. den then completes them, checks them and explains a mistake.
- For extension authors: a command can return a list with rows and actions, which den shows as a menu. `den.ui.list_changed` tells den that the rows changed. In `den test`, `test.command` gives the list as data and `test.action` runs an action. An action that deletes uses `ctrl+d` and sets `confirm = true`: den then asks for a second press of the key.
- When a tool calls other tools, the transcript shows these calls under it: those that run at once, and all of them after a click on the call.
- For extension authors: a tool can call other tools with `call.run` and `call.run_all`, several at the same time. This needs the new capability `tools`. Handlers of `tool_call` and `tool_result` run for these calls too, and get the id of the calling tool call as `parent`. The model gets only what your tool returns. `den.tools()` lists the tools with their descriptions and parameters.
- For extension authors: a tool can wait outside of the request until the model needs it. Set `deferred` to the name of its group. The request leaves it out while the model has a tool with `finds_deferred`, such as `codemode`, which finds it with `den.deferred_tools`. The event `deferred_tools` lets you complete the list first.
- For extension authors: `call.parent` tells a tool which tool call made it, and `session_start` has the names of `--tools` in `tools`.
- For extension authors: `den.ui.form` asks the user questions with options and waits for the answers. The user chooses one option or several, answers in their own words, adds notes, and reviews all answers before sending them. They can also ask for an explanation first, decline with Ctrl+N, or cancel with Esc, which also stops the turn. The top of the form names the keys. `den.ui.shows_forms()` is false in `den -p` and in an editor, so you can leave out a tool that needs a form. In `den test`, the option `forms` and `test.answers` answer the forms.
- For extension authors: `den.tool` takes `words` and `subject`, which say how the calls show: `Searched the web 2 times` in place of `Called 2 tools`, and a text such as `{query}` in place of JSON. The model gets neither, and an older den ignores them.
- For extension authors: `top_level = true` in `den.tool` makes a top-level tool. Its calls always show at the left edge of a tool group, and the group line does not count them. With `open = true`, the result of such a call starts open.
- A question of an extension can wait in the background while the agent goes on. A row above the input tells you, and your input stays as it is. Press Alt+A to answer, and again to set the question aside. `/keys` changes the key.
- For extension authors: `den.ui.form(form, { background = function(result) … end })` returns at once, and calls the function when the form is over. `den.ui.shows_forms({ background = true })` says whether the client can show such a form.
- Alt+V also works while you type an answer or a note in a form. The image shows as `[Image #1]`, as in the input: delete that text to remove the image. An image without a text is an answer too.
- For extension authors: the result of `den.ui.form` has a `reason` when den closed the form: `cancelled`, `reload`, `session` or `exit`. In `den test`, the answer `{ reason = "cancelled" }` cancels the turn.
- For extension authors: `den.ui.insert` takes the path of an `image`, and puts text and images into the text field of an open form too. A key of your extension now works there. The images of an answer have a `mark`, the part of the text that stands for them, and den refuses an image that is gone.
- An option of a form can have a preview: a text, such as a drawing, or an image. It stands beside the options, and on a narrow screen below them. `d`, `u` and the mouse wheel scroll a long one. A terminal without images shows a link and the text.
- For extension authors: give an option a `preview` with a `text`, and an `image` if you have one. An image needs the capability `fs` or `fs:cwd`.
- For extension authors: `den.fs.read(path, { max_bytes = n })` reads only the start of a file.
- While a question of an extension is open, den tells the terminal that it waits for you. An app such as the Herdr GUI then shows den as blocked.
- For extension authors: `den.ui.image(path, text)` shows the user an image file in the conversation. Ghostty and kitty draw it, also inside tmux with `allow-passthrough on`. Another terminal shows a link that opens the file, and an editor the text and the path. The model gets nothing of it, and the session file keeps only the path.
- For extension authors: a `tool_call` handler with the option `block_on_error` stops the call when the handler fails or runs too long. Without it, the tool runs.
- For extension authors: `den.prompt` takes the id of a `session`. It sends nothing when another session is open by then.
- For extension authors: `den.prompt` and the result of a tool take a `record`, which den writes in the same line of the session file. So after a crash your extension knows whether the text reached the model. With `starts_turn = false`, a prompt waits for the next turn. `session_start` has `reloaded` after `/reload`.
- For extension authors: `before_compact` replaces the summary of the model, chooses what stays and can wait for one more reply. `before_reply` gives the model a text in the middle of a turn, which the transcript shows.
- For extension authors: `den.session.open` opens a new session from a command, with a model, a thinking level, a first prompt such as `/skill:tdd fix it`, and a record for the new session. `/resume` shows it under its `parent`. It needs the new capability `session.open`.
- For extension authors: `den.http.open` takes `idle_timeout`, which ends a request only when no data comes.
- For extension authors: `den.sessions` lists the groups of sessions of all projects, moves old ones to the trash in `~/.den/trash`, puts them back and deletes them. A session that is open in any den stays. It needs the new capability `sessions`. The extension `session-cleanup` of den-extensions uses it.
- For extension authors: `den.session.history()` gives the conversation of the open session, as the model has it now.
- For extension authors: `den.session.read(path)` gives the text of a session file without the data of its images. Use it in place of `den.fs.read`, because a session with many images does not fit in the memory of an extension.
- For extension authors: `session_start` has the field `terminal`, which says whether den owns the terminal. `interactive` still says whether someone drives the session. Check `terminal` before you claim the terminal: a den can be driven without one. In `den test`, the option `terminal = false` beside `interactive = true` tests that.
- den can change itself for you. It ships its guides and tells the agent where they are, so you can ask for a theme, a setting, a skill or an extension.
- Guides for [each way to change den](https://github.com/saifymatteo/den/blob/main/docs/README.md): settings, themes and keys, instructions and skills, models, MCP servers and extensions.
- After the name of a command and a space, the popup shows what the command accepts, with a description: type `/mcp ` for its subcommands, then `/mcp off ` for your servers. The commands of den do the same, such as `/theme `, `/thinking ` and `/changelog `. Tab completes and Enter runs. Enter with no row marked runs the command as it stands.
- `@` in the input opens a popup of the files and directories under the working directory, without those that git ignores. Typing filters, Enter or Tab puts the path into the prompt, and Tab on a directory shows what is in it. `@~/`, `@../` and `@/` complete paths outside the working directory.
- `/context` has a part for each instruction file, with its path and its tokens, and one for the environment. Enter opens one file alone. The model gets the same text as before.
- For extension authors: a `before_turn` handler can return `{parts = {{title, text}, …}}`, several texts for the system prompt that `/context` shows apart.
- When the model reads a skill, the transcript always shows it, as `▸ ✓ skill tdd` in the color of a skill. `Read 3 files` does not count it.
- `/resume` shows a tree: a fork stands under its original, and a subagent under the session that started it. The group used last comes first, `•` marks the current session, and typing gives a flat list of matches. Subagents that ran before this version do not show.
- `/settings` has the checklist `Top-level tools` with all tools, those of MCP servers too. The calls of a tool that you turn on always show at the left edge of a tool group. An extension can turn on its own tools, and your choice wins. den itself turns on none.
- `--resume` with the id of a subagent opens its session as a normal one, with all tools, so you can ask it more. For this, an extension starts the subagent with the new flag `--parent <session id>`. `/resume` and `--resume` refuse a subagent that still runs.

### Changed

- While den compacts, a band at the end of the transcript says so, also inside a turn. When it is done, the same band has a `✓`, the sizes and what the summary replaced. A click opens the summary. `/resume` shows the same.
- The text of a message of an extension, such as a report, no longer repeats its title. `copy text` still gives the whole text.
- The title of a background job that ended also says how long it ran: `Background job 1 ended after 12 s: [exit code 0]`.
- A tool call shows its first text argument, such as the query of a search, in place of JSON. Calls of tools without a text argument still show the JSON.
- A session opens in one den at a time. `--resume`, `--continue` and `/resume` refuse one that is open in another den, and say so. Before, both wrote to it and mixed up its history. After a crash, the session is free again.
- With the extension `codemode`, the tools of MCP servers no longer fill the context. The model gets one line for each server, with the new field `description` of `mcp.json`, and looks the tools up in a script. To show the tools of a server to the model as before, set `"direct": true` for it. Without `codemode`, nothing changes.
- A session file holds the images that the model saw. You can copy it alone to another machine, and it goes on with them. den no longer writes to `~/.den/images`. An older session takes its images from there when you open it, so keep that directory while you have older sessions. When an image is gone, the model gets a note and the session goes on.
- Images that you paste with Alt+V go to the temp directory of the system, where only you can read them. den writes nothing to `~/.den/clipboard` any more.
- In `/settings`, Ctrl+D removes an API key, a number or a name that is no longer there. Press it twice. When there is nothing to remove, den says why. An empty line no longer deletes an API key.
- `/settings` saves each change at once, not only when you leave it. The changes still take effect when you leave, with one reload.
- `/settings` shows your skills as a checklist: `[x]` is on, and Enter turns one on or off. Before, you typed the names of those that are off. den keeps your old choice.
- `/jobs` opens a list of the background jobs. Enter shows the output of one, and Ctrl+X stops it. The model gets a note about the stop with your next prompt. A job that ends changes its row while the list is open.
- `/mcp` opens a list of your servers with their state. Enter turns one on or off, and Ctrl+R restarts it. The list stays open and shows what changes. The typed forms, such as `/mcp restart <server>`, still work.
- The line above the input shows a changing word and the time while the agent works, such as `Cooking · 12s`. It no longer repeats the command that the transcript shows. A compaction or a reload shows its own text there, also when it starts inside a turn or after a wait.
- A tool call that stands alone shows as one row, without `Ran 1 command` before it. One click opens its output, also the text of a skill. The signs of all rows line up.
- A thin line separates the calls of a tool group, and the copy buttons of a call show in it.
- Failed and running calls stand at the left edge of a closed tool group, those that run last. In an open group, the calls that its line counts stand in their order, one step to the right. Skills and the calls of top-level tools stand below them, at the left edge.
- `/widgets` shows its rows under headings: `Info`, `Status`, `Above the input` and `Look`.
- `/reload` clears the results and the errors of earlier commands, as in pi: only the conversation stays, and the result of the reload. The error of a reply that failed or was cancelled stays too.
- A session that goes on shows an error only where a reply failed or was cancelled. Errors of earlier commands no longer come back, and sessions of an older den show none.
- The result of a command has no `·` before it. Over a result of several lines stands the command, such as `/hindsight`.
- `/tree` names who wrote each entry, `user:` or `assistant:`, in colors. Tools, notes and summaries are dimmer.
- `/settings` says what each extension does, not how many options it has.
- `/model` and `/thinking` mark the current value with `•` and the one of a new den with `default`, which you can type to find it. `/theme` and the lists in `/settings` mark the current value too.
- Sizes of a context are short everywhere on the screen: `/model` shows `200k` and `1M`, not `1000000 tokens`.
- `/model` opens at once and adds the models of each provider as they arrive, so a slow provider no longer holds up the others. The list of models in `/settings` does the same.
- `/context` shows the text of each part as rendered Markdown. Enter again shows the exact text that the model gets, in the colors of Markdown and JSON. The output of tools stays plain.
- Headings of level 3 and deeper show without their `#`, in replies too. They have the color of a heading, but are not bold.
- A command refuses what it does not accept, and the error lists what it does: `/mcp on nope` names your servers, and `/new foo` no longer starts a session.
- ⚠ For extension authors: a command that declares no `argument` and no `subcommands` takes no text after its name any more. Declare what your function reads, or the user gets an error.
- ⚠ The extensions `agents` and `hindsight` of den-extensions need their new version for `/agents stop` and `/hindsight refresh`. Run `den update --extensions`.
- A link in a reply shows only its text, and a click of the terminal (Ctrl+click in most) opens it. In tmux, screen and terminals that den does not know, the URL still shows after the text.

### Fixed

- A reply of Claude can take longer than 3 minutes. den stopped it, also while it still wrote. Now den stops a reply only after 3 minutes without any data, and one of another provider after 10.
- Esc no longer waits for a slow text search in an extension: den stops a pattern that runs too long.
- An endless loop in an extension can no longer freeze den when the message handler of `xpcall` or a `__close` has it: den stops it, as any other.
- No process stays behind when den closes while it starts one, such as an MCP server.
- A question in the background stays when `/tree` fails to get the summary of a branch.
- For extension authors: a process that ended keeps its output and its exit until you read them. Before, a late `read` failed with `no process`.
- Several tools of one MCP server can run at the same time. Some of these calls failed with `StreamSink is bound to a stream`.
- den refuses an image with more than 50 million pixels. Before, a small file could unpack to an image that takes about 1 GB of memory.
- A resumed session keeps the size of the context that the model reported. Before, den could show a Claude model with 1M tokens as `260k of 200k` and compact far too early.
- With several MCP servers, a resumed session or a `/reload` no longer pays for the whole context again when the servers start in another order. The tools now always have the same order.
- With a provider that does not give the size of its context, den no longer compacts before each reply.
- A prompt in the input keeps its pasted images after `/reload`.
- A heading inside a list has the style of a heading.
- A URL that wraps opens as a whole, not only the part on one line.
- Text that you select with the mouse is marked while you drag, not only after you release the button.
- The output of a tool no longer ends with an empty line, and the count of hidden lines leaves it out.
- A click on the line of an open tool group closes it, also when all its calls failed or still run. Before, the line had no sign and the click did nothing.
- An error of a tool that starts with empty lines shows its first line with text in a closed tool group. Before, that line was empty.
- A command takes its text also from the next line: `/name`, a new line, then the name. Before, den called it an unknown command.

## [0.5.0] - 2026-12-31

### Added

- A new session starts with the version of den and what loaded: the context files, the skills, the MCP servers and the extensions. Ctrl+O or a click shows all names, and where each comes from. `/settings` turns it off.
- den loads each extension that you put into `~/.den/extensions`, without `den install`. A link to a directory works too.
- `extensions` in `settings.json` is a list of sources that you can write yourself, such as `"~/code/my-extension"`, `"git:github.com/user/repo"` or `"git:github.com/saifymatteo/den-extensions:web"`. `den install <directory>` writes `~` too, so machines can share the file.
- `den install <source>:<directory>` installs one extension of a collection.
- JSON schemas for all configuration files: your editor completes the names and marks mistakes. Add the line `$schema` from the [README](https://github.com/saifymatteo/den/blob/main/README.md#configuration-files). A new `settings.json` or `keybindings.json` has it already.
- For extension authors: `den.ui.loaded(kind, names)` adds what your extension loaded to that list.
- Alt+Up takes the last queued prompt back into the input, so you can edit it or drop it. Press it again for the one before. `/keys` changes the key.
- Ctrl+Up and Ctrl+Down scroll to the prompt before or after, and Ctrl+Home to the oldest text, as in pi.

### Changed

- Queued prompts stand under one title, such as `queued, after this step`. Each line no longer repeats it.
- A table has a line between all rows, not only when a cell wraps.
- den reads the old form of `extensions` in `settings.json`, and writes the new list at the next change of a setting. ⚠ An older den does not start with that list. When machines share the file, run `den update` on all of them.
- `settings.json` no longer has the `capabilities` of an extension. den still asks when an update from git wants more access, but not for a directory. On a new machine, `den update --extensions` asks once; a script needs `--yes`.
- After `den install <source>` of a whole collection, `den update --extensions` adds its new extensions too, after a question.
- ⚠ An extension that is alone in its git repository needs `den update --extensions` once, because its files have a new place.
- den reads `AGENTS.md` when it starts, no longer at the first prompt. After a later change of the file, use `/reload`.
- Home and End go to the start and end of the line, not of the whole input, as in pi. `/keys` changes them.
- Up on the top line goes to the start of the input first, and Up again shows the earlier prompts, as in pi. Down on the bottom line goes to the end.

### Fixed

- Ctrl+O works in every terminal on macOS, such as Terminal.app. The system kept the key for itself.
- The Herdr GUI no longer shows den as working after den has answered a message from another agent.
- Up and Down move by the rows of a long line that wraps. Before, they left it for the earlier prompts.
- Ctrl+Left and Ctrl+Right stop at the end of a line.

## [0.4.0] - 2026-12-30

### Added

- Release notes: after an update, den shows what changed. `/changelog` shows all releases, `/changelog <extension>` those of an installed extension. The changelog of den is in the binary, so it needs no file.
- A sidebar of full height. The session, the model, the context and the widgets of extensions, such as Claude usage and jobs, are at its top, and the status items at its bottom. On a narrow terminal, one line under the input has them in short, and Ctrl+P opens a panel with all. A thumb at the right shows when there is more to scroll to. `changes` of den-extensions adds the changed files. Extensions add their own with `den.ui.widget`.
- `/widgets` shows, hides and orders everything in the sidebar, also the parts of den itself.
- The line above the input tells what the agent does and for how long, then `✓ done` or `✗ stopped`. A light runs along it while the agent works. `/widgets` and `/settings` change the motion: `full`, `calm` or `off`.
- A room at the top of the sidebar, whose lamp goes on while the agent works. `/widgets` hides it.
- `/widgets` and `/settings` turn on icons in the line of a narrow terminal, for a nerd font.
- `/theme` chooses the colors: seven built-in themes, or your own in `~/.den/themes`.
- `/settings` changes the options of den and of its extensions. It keeps keys and tokens in `~/.den/auth.json`.
- `/tree` goes to another point of the session, and `/fork` goes on in a copy of it.
- `/context` shows all that the model gets, `/thinking` sets the thinking level, and `/jobs` lists the background jobs.
- `/keys` and `~/.den/keybindings.json` change the keys.
- `agents`, in den-extensions: the model delegates a task to a subagent with its own context.
- `session-rename`, in den-extensions: names a session from its first prompt.
- `agent-messages`, in den-extensions: the tool `message_agent` messages other agents in the terminals of the Herdr GUI.
- `hindsight`: `/hindsight` shows the state of the memory and refreshes pages, the status item counts paused pages, and `requireGitRepo` keeps memory off outside a git repository.
- An option keeps `read`, `write` and `edit` in the working directory. It does not confine `bash`.
- Skills work inside a prompt: type `/` in the text.
- Copy buttons for each part of the transcript. The mouse also copies text outside the transcript.
- The unsent prompt survives a quit and a crash.
- `den install <source>` installs all extensions of a collection after one question, and `den install <source> <name>...` only some. They update together. `/extensions` and `den remove` work on each one.
- For extension authors: an extension can have several Lua files. `require("text.cut")` loads `text/cut.lua`. `require("den.paths")` finds the home directory, `~/.den` and `~/.agents`, and joins paths.
- For extension authors: `require("den.sse")` reads a stream of server-sent events, and `require("den.frontmatter")` the fields at the top of a Markdown file. `require("den.text")` cuts text at a whole character, and `require("den.mask")` hides secrets in a text.
- For extension authors: `den new <name>` makes an extension that works, with a tool, a test and the types for your editor.
- For extension authors: `den test <directory>` runs the tests of an extension, written in Lua, without a model and without your data. It loads each `test/<name>_test.lua`.
- For extension authors: a directory can hold several extensions that share modules. `collection.json` names their directories, `{"extensions": ["one", "two"]}`, and the shared modules are in `lib/` beside it. `--extension <collection>/one` finds them too.
- For extension authors: [a guide](https://github.com/saifymatteo/den/blob/main/docs/extensions.md) leads from an empty directory to a working tool, and describes every function and event. Types for the Lua language server let an editor complete `den.` and mark mistakes.
- For client authors: the message `{type: session}` asks for the session, and `lib/src/core/protocol.dart` defines every message.

### Changed

- ⚠ den no longer has `redact`, `web`, `hindsight` and `herdr` built in. They are in the collection [den-extensions](https://github.com/saifymatteo/den-extensions), with the new ones named above: `den install git:github.com/saifymatteo/den-extensions redact web`. Your options and keys stay. den shows the command for those that you had on, until you install them or turn them off in `/extensions`. `den -p` prints it on stderr.
- ⚠ Without `redact`, den masks no secrets in tool output.
- ⚠ den no longer reads the global instructions of pi. Copy `~/.pi/agent/AGENTS.md` to `~/.den/AGENTS.md`, or to `~/.agents/AGENTS.md`, which other tools can share.
- ⚠ den no longer reads the skills of pi, or its list of skills that are off. Copy the skills in `~/.pi/agent/skills` to `~/.den/skills` or `~/.agents/skills`. In `/settings`, under `skills`, enter the names of those that are off, such as `tdd, pdf`.
- ⚠ den no longer reads the MCP servers of pi. Copy `~/.pi/agent/mcp.json` to `~/.den/mcp.json`. If you have both, copy each server whole into `mcpServers` of den's file: an entry with only `enabled` is not enough.
- ⚠ den no longer reads pi's `models.json` and `auth.json`. Copy the providers from `~/.pi/agent/models.json` to `~/.den/providers.json`. ⚠ A literal key is not accepted there. Put each key into `~/.den/.env` and write `"apiKey": "$NAME"`. The form `${NAME}` does not work, also not in `headers`.
- ⚠ `web` has its own service and key, and reads nothing of 9router or pi. Choose the service in `/settings` and enter the key there, or set `WEB_API_KEY`.
- ⚠ For extension authors: the status position `bar`, the style sections `bar` and `footer`, and the borders in styles are gone.
- ⚠ For extension authors: an extension with an unknown capability in `extension.json` does not load, also with `--extension`. den names the capability.
- den has one look of its own, around the sidebar.
- The history of the Up key is in `~/.den/history`, not in `~/.den/prompts`. den moves the old directory at the first start.
- The system prompt stays the same in a session, so the prompt cache holds and costs less. The date now stands in the conversation, and again when it changes. `/context` shows such text of extensions at its place, as `message · <extension>`.
- ⚠ `hindsight` 1.0.0 still changes the system prompt. Run `den update hindsight` to get the version that does not.
- For extension authors: a `before_turn` handler can return `{message = text}` for text that changes, and gets `sent`, its messages that the model still has. `test.event("before_turn")` returns `{system, messages}`.
- An open skill, report or other message of an extension shows its Markdown rendered.
- An open `read` shows the file in the colors of its language, for 55 languages.
- `claude-code`: `/model` lists full model ids. Opus 5.6, Sonnet 5.6 and Fable 5.2 take a change of the tools without a new cache.
- `den -c` and `/resume` go by the last use, and skip a session that was only opened.
- Prompts that wait show above the input. Skills, reports and command results no longer look like your prompts.

### Removed

- `den-look`: its look is replaced by the new one.
- `herdr-gui`: `herdr` now serves both herdr and the Herdr GUI. Install `herdr` from den-extensions if you used `herdr-gui`.

### Fixed

- A restart, `/reload` or a changed set of extensions keeps the prompt cache.
- The open output of a tool with thousands of lines no longer slows down den, and its long lines wrap under their start.
- The popup of the commands keeps the descriptions in one column, also beside a long name such as `skill:improve-codebase-architecture`.
- The cursor no longer jumps around while den draws, which showed with a cursor shader of Ghostty.
- F1 to F4 work as keys in Ghostty, kitty and other terminals with the kitty keyboard protocol.
- A cancel keeps the partial reply, and never asks the provider again.
- No child process stays behind after a signal, a cancel or a quit.
- A command of a tool can no longer take the terminal from den.
- A broken extension of yours no longer stops the start of den.
- An update of an extension that fails halfway keeps the old version.
- `claude-code`: after overage billing, den sends nothing until the limit resets. A `claude` that gives no output is stopped.
- `den -p` exits with 1 only for a failed turn or command.
- `http-providers`: a long error of a server that echoes your key no longer shows the start of the key.
- Work that fails, such as a command on a full disk, no longer blocks the prompts after it or the exit of den.
- For extension authors: an error of a `den` function names the line of your code that called it.
- For client authors: a message with a missing or wrong field gives an `error` that names the field, and den goes on.

## [0.3.0] - 2026-12-28

⚠ After an update from 0.2.1 or older, `web`, `den-look`, `hindsight`, `herdr` and `herdr-gui` are off by default. Turn on the ones you use with `/extensions`.

0.2.1 and older have no `den update`: run the install command once more.

### Added

- `den update` installs the latest release, and `den --version` prints yours.
- `/extensions` turns extensions on or off. `den install`, `den remove`, `den list` and `den update --extensions` manage third-party ones.
- MCP servers, from `~/.den/mcp.json` and from pi.
- den opens without a provider and says how to choose one.
- The mouse copies text from the transcript.

### Changed

- A new den has a minimal set of extensions on.
- The TUI draws less while the model replies.

## [0.2.1] - 2026-12-27

### Added

- `install.sh` and `install.ps1` download the public release, also for macOS.

## [0.2.0] - 2026-12-27

### Added

- Skills: den lists them for the model, and `/skill:<name>` runs one.
- Background jobs in `bash`.
- `read` shows images to the model, and Alt+V puts the image on the clipboard into the prompt.
- The `fetch` and `search` tools of `web`.
- A prompt sent during a turn joins it after the running tool calls.
- den reads the global `AGENTS.md` and those of the parent directories.

## [0.1.0] - 2026-12-27

The first release: the core, the TUI, `den -p`, Lua extensions, and the providers `claude-code` and `http-providers`.
