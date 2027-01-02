# 0037: A command of an extension opens a session

Status: accepted (2027-01-02).

## Context

A workflow has phases, such as plan, build and review. Each one works best in a fresh context, with its own model. In den, the user had to type `/new`, `/model`, `/thinking` and then the prompt. pi has `ctx.newSession` for this, and the extension `pi-flow` uses it. No extension of den could do the same.

## Decision

- **`den.session.open(spec)`** starts a new session in place of the open one. `spec` has `model`, `level`, `parent`, `record`, `prompt`, `message` and `label`, all optional. It returns the id of the new session.
- **The capability is `session.open`.** It allows more than `prompt`: the extension chooses the model, which costs money, and can run a command of another extension as the first prompt. So the user approves it apart.
- **It works only in a command that the user runs, once for each run.** The core runs commands one after another and never during a turn, so nothing else writes to the log while it changes. A call from a tool, a key, an action of a list or an event gets an error.
- **den checks everything first.** An unknown model, level, parent, field or command is an error in Lua, and the old session stays open. The extension can then put the command back into the input. A model is known when the list of its provider has it. A list that fails is an error too. For a provider without a list, den takes any name.
- **`prompt` counts as typed by the user.** `/skill:<name> text` runs that command. Commands of den do not work there. The log still has the name of the extension in `from`; `request` with the same text says that the user typed all of it.
- **`message` is a text of the extension**, after the prompt, as a `message` entry with a label ([ADR 0031](0031-compaction-by-extensions.md)). The transcript shows it, because it tells the model what to do. Without a prompt, it starts the turn.
- **`record`** is in the log before `session_start` runs, so the extension finds its state there as after a restart ([ADR 0014](0014-records-of-extensions.md)).
- **The first prompt starts when the command ended, before all that waits.** When the command fails after it opened the session, den sends nothing.
- **`parent`** goes into the `session_start` entry as `opened_from`. `/resume` shows the session under it, without a word such as `fork`. One whose parent is gone stands at the top level.
- **`den.session.history()`** gives the conversation of the open session, in the form of `messages` of `before_compact`. A command can hand it over to the session that it opens. It needs no capability, because `session_start` and `before_compact` give the same.

## Considered options

- **`den.prompt("/new")` and commands of den in a prompt.** A failed `/model` would leave the user in an empty session, and the prompt could go to the wrong model.
- **Open the session when the command ended.** The extension would not get the error of an unknown model.
- **Allow it in every handler, and wait for the end of the turn.** A tool could then take the session away from the user without a question.
- **Use the kind `fork` for the parent.** A fork has the conversation of its original, and an opened session has none of it.
- **Take an unknown model and warn.** The user asked for that model, and another one can cost more or do worse.
- **The capability `prompt`.** Extensions that have it today would get more than the user approved.

## Consequences

- A first prompt that starts with `/` and names no command is an error, as in the input of the TUI.
- A command that is the first prompt cannot open a session, so sessions never open each other in a circle.
- An older den puts an opened session at the top level of `/resume`.
- An older den does not load an extension that names `session.open`.
