# 0027: A new session shows what den loaded

Status: accepted (2026-12-31).

## Context

A new session started almost empty. To see which skills, instructions and extensions loaded, the user had to open `/extensions`, `/context` and the popup of `/`. pi shows them at its start, and Matteo wants the same in den.

The core and the TUI know no extension by name. So neither can know what a skill or an MCP server is.

## Decision

- A new function, `den.ui.loaded(kind, names)`: an extension tells what it loaded, such as `den.ui.loaded("skills", {"tdd"})`. It needs no capability. Several extensions can share a kind. A name can be `{name, from}`, where `from` is the directory or file that it comes from.
- The core adds the kind `extensions`, because only it knows them. The `session` message has all as `loaded`.
- The TUI shows them as the first block of the transcript, with the version of den. Closed, it has one line for each kind. A click or Ctrl+O shows all names, grouped by where they come from. A path for each name would take a line for each skill.
- The block shows at the start, after `/new` and after `/reload`. It does not show in a session that goes on (`--continue`, `/resume`, `/fork`, `/tree`), whose conversation matters more.
- The option `show_loaded` turns it off.
- It is only information, so nothing waits for it: `mcp` names the servers that are on, before they connect. A server that fails has its status item.

## Considered options

- **The TUI finds the names in the data that it has**, such as the commands that start with `skill:`. This needs no function, but ties the TUI to single extensions.
- **A widget in the sidebar.** It takes room all the time for something that is read once, and a narrow screen hides it.
- **A message for each call.** The block shows only at times when the core sends the list anyway.

## Consequences

- `context` reads the instructions when the session starts, no longer at the first prompt. So the block names the files that the model gets. A change of a file after the start needs `/reload`.
- A call after `session_start` shows only at the next `/new` or `/reload`.
