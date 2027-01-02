# 0044: An extension says how its tool calls show

Status: accepted (2027-01-02). Extends [ADR 0018](0018-a-look-of-its-own.md) and [ADR 0035](0035-options-with-names.md).

## Context

A tool of an extension showed as `Called 1 tool {"query":"…"}`. The user did not know which tool ran, and read JSON. The TUI had a table with words for the tools that it knew, so each new tool needed a change of den. And a call that matters to the user, such as a question to them, looked like any other.

## Decision

### Four fields of `den.tool`

All four are optional.

- **`words = {verb, one, many}`** names the calls in the line of a tool group: `{verb = "searched the web", one = "time", many = "times"}` gives `Searched the web 2 times`. Tools with the same words count together. Without `words`, den uses its own table, then `called`, `tool`, `tools`.
- **`subject`** says what a call line shows after the name. It is one template or a list. `{name}` stands for the first line of that argument, and the first template whose arguments are all there wins. So a tool with several uses has one for each. Without a template that fits, den uses the rules for its own tools, then the first text argument, then the JSON.
- **`top_level = true`** makes the tool a **top-level tool**: its calls always show at the left edge of their group, and the group line does not count them. den itself makes no tool top level.
- **`open = true`** lets the result of a top-level call start open.

A wrong value is an error that names the field, so the author finds the mistake. An older den ignores the fields, because `den.tool` passes on only those that it knows.

### How clients get them

- **The facts are about the tool, not about a call.** The `session` message has them for each loaded tool, and a `tools` message follows when tools come or go, such as those of an MCP server. The log has nothing of them. So a resumed session, also one of an older den, shows the facts of today.
- **The model never gets them.** They are not in the request and not in `den.tools()`, because a tool such as `codemode` gives that list to the model. So the prompt cache holds.
- **The core sends data and the client draws.** Another client can show the same facts in its own way.

### The option of the user

- **The core option `Top-level tools` has a yes or no for each tool name.** The names and the defaults come from the loaded tools, those of MCP servers too. The choice of the user wins over the extension.
- **`settings.json` holds only what the user changed**, each name with `true` or `false`. Going back to the default removes the name. So a new default from an update still reaches the user. A name whose tool is not loaded stays.
- **This is a new type of option**, next to `list` and `numbers`. A `list` holds the names that are off, so it cannot tell a changed default from a choice of the user.

## Rejected options

- **A box around each call**, as the card of pi. A prototype had it in the real TUI, and the user rejected it: den keeps its bands.
- **Thinking inside a tool group.** The prototype had it too. `Thinking...` stays where it happened and ends the group.
- **Calls without a background or without blank rows.** The user rejected both.
- **A custom view of a result, or icons for kinds of tools.** An extension gives data, and the client draws it.
- **The facts in each `tool_call` entry.** The log would repeat them, and old sessions would keep the old look.
- **A function for the subject.** The client would have to ask the extension for each call, also for those of a resumed session. A template is data.

## Consequences

- Without its extension, an old call shows `Called 1 tool` and its first text argument.
- A `tools` message can come after the first call of a new tool. A client looks the facts up when it draws, not when the call comes.
- den does not compare the names in a template with `parameters`. A template with a wrong name never wins.
- A tool of an extension that has the name of one of den can replace its words and its subject too.
