# 0034: A command declares its arguments, and can return a list

Status: accepted (2027-01-02).

## Context

After `/mcp `, nothing told the user what the command offers. An extension got the raw text after the name and read it itself, so each had a parser and an error of its own. The only help was a usage such as `[on|off|restart <server>]` that the author wrote into the description. den itself did the same for `/theme`, `/thinking` and `/changelog`.

`/mcp`, `/jobs` and `/agents` printed plain text. To act on a row, the user typed a command with the name or the number of that row.

## Decision

- **A command declares one argument or a list of subcommands.** An argument has a name, a description, whether it is required, and optional choices. Without choices it is free text. A subcommand has a name, a description, a function and at most one argument. Its name can have several words; the longest match wins.
- **den refuses what is not declared**, before the function runs. The error lists what the command accepts. A command that declares nothing takes nothing.
- **Choices are a list or a function.** den calls the function when the popup needs it, outside the queue, so it also works during a turn. It calls it again when the command runs, to check the value.
- **Clients ask for choices with the message `choices`.** `commands` says only that there are some, because they can change at any time.
- **The commands of den use the same declaration.** The TUI reads its own commands with the code that the core uses (`Command.read`), and knows the choices that the core does not, such as the themes.
- **The popup never runs something by surprise.** After the space it marks no row when the command can run as it stands, so Enter runs that. Enter on a row that still needs an argument completes it.
- **A wrong declaration stops the load of the extension**, also an unknown field. A forgotten completion then shows to the author and not to a user.

### Lists

- **A command can return a list**: a title, rows, actions, and a text for no rows. A row has the fields of a widget row ([ADR 0017](0017-widgets.md)), an id, and an optional group. This adds a menu to the extension API. Custom overlays stay out of version 1: the extension gives data, and the client draws it with the picker of its own menus.
- **An action has a key, a label and a function that gets the id of the row.** The key is Enter, or Ctrl with a letter that neither the filter line, nor den, nor a terminal uses. Ctrl+X is free for it, although it cuts text in the filter line: nobody cuts there, and it is a good key for "stop". A letter alone always filters.
- **den asks the command again for the rows**, after each action and when the extension calls `den.ui.list_changed`. So the extension keeps no copy of what the screen shows, and den does not poll. The mark stays on its id. The requests run one after another, so an old answer never replaces a newer one.
- **An action runs at once**, outside the queue, also during a turn, as an extension key does. Its error shows at the list and not in the session. A text that it returns shows as a page.
- **The core keeps the functions.** Clients get only the key and the label of an action, and whether it needs a second press ([ADR 0036](0036-delete-with-ctrl-d.md)), and send the command, the key and the id of the row. The core refuses a row that is gone.
- **The client without a screen makes the text.** `den -p` prints a line for each row. So the core sends the same message to each client.

## Rejected options

- **Both ways for a time, raw text and declared arguments.** An extension that declares nothing would go on without completion, and nobody would notice.
- **Several arguments for a command.** No command of den or den-extensions needs them. Quotes and the order of values would need rules.
- **A usage text that den reads**, such as `on|off <server>`. It has no descriptions, no functions and no live values.
- **Choices inside the `commands` message.** It would call every extension for each `/`.
- **No check of a value against the choices of a function.** Each extension would need its own error again.
- **The extension sends its rows to an open list**, as it does for a widget. It would have to know which list is open.
- **Functions in each row.** A list of 20 rows would register 60 functions for each change, and the keys in the top line would change with the mark.
- **A letter alone as a key.** It would take typing away from the filter, which every other menu has.

## Consequences

- ⚠ Each extension that reads text after its command must declare it. Until then the user gets the error for an unknown argument. The changelog says so.
- A value that is not among the choices never works, so an author gives no choices when other values are valid too. `/resume <session id>` does so.
- den can change how it shows arguments without a change of any extension.
- A command that returns a list runs often, so it must change nothing and be fast.
- The output of a job in `/jobs` goes straight to the screen. It is no tool output, so `redact` does not mask it. Neither the model nor the event log gets it.
