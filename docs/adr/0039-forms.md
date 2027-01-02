# 0039: An extension asks the user with a form, as data

Status: accepted (2027-01-02).

## Context

The agent can only ask in its reply, and the user types the whole answer. pi has `ask_user`: a form with choices, notes and images. It draws the form itself, so it works in the terminal of pi and nowhere else. Editors drive den over the Agent Client Protocol ([ADR 0042](0042-den-in-an-editor.md)). It has [flat forms](https://agentclientprotocol.com/protocol/v1/elicitation) only, and `den acp` shows none yet.

## Decision

- **A form is data in the client protocol.** An extension calls `den.ui.form` and waits. The core sends `form`, the client answers with `form_answer`, and the client draws it. The fields are in [protocol.dart](../../lib/src/core/protocol.dart). They cover all that is planned: several questions, multiple choice, previews, notes, images and a request for an explanation.
- **Each optional part has a text in its place.** A preview always has a text, also beside an image. A client can leave out previews, notes and images, and an answer without them is valid.
- **The answer is `submit`, `decline` or `cancel`.** A submitted form can have questions without an answer: they are missing in `answers`. A request for an explanation is a submitted form with `clarify`.
- **Own words stand apart from the chosen options**, in `own`. Every question takes them, so the agent never mistakes a typed text for one of its options.
- **The core cancels the turn.** When the user cancels a form, the core stops the turn that waits for it, as the message `cancel` does. So every client does the same. After a decline the agent goes on.
- **The core closes a form that nobody can answer**: after a cancelled turn, a reload, a change of the session or of the branch, and at the exit. The extension gets `cancel` with `closed = true`, so it can tell this from the user, and the `reason`, so it can tell a cancelled turn from a close after which the form should come back. At the exit, a turn that waits for a form stops. Else den would wait for an answer that cannot come.
- **`form_closed` follows each `form`**, whatever ended it. So a client needs one rule to take a form away. The core ignores an answer to a closed form. It refuses an answer that does not fit, and then the form stays open.
- **The client says at the start whether it shows forms**: `CoreOptions.forms`, apart from `interactive`. An extension reads it with `den.ui.shows_forms()` while it registers its tools. It never changes while den runs, because another list of tools costs the prompt cache ([ADR 0024](0024-stable-system-prompt.md)).
- **Without forms, `den.ui.form` raises an error.** An invented answer would look like one of the user.
- **No field type for a secret.** A field that the core does not know is an error. Secrets go into `/settings` ([ADR 0012](0012-secrets-in-auth-json.md)).
- **No capability, except for an image.** A form gives an extension nothing that it could not get before: a `prompt` handler reads each prompt of the user without one. The form names its extension in `from`, and a client shows that.
- **The image of a preview needs `fs`.** The client reads that file for the extension. So the core checks its path as that of `den.ui.image`, also for `fs:cwd` and `confine_files`, and gives the clients an absolute path. A missing file is no error, because a form can come back after days: the client shows the reason and the text.
- **A preview has no path of a text file.** The extension reads the file (`den.fs.read` with `max_bytes`) and gives the text. Each client then shows it without access to the file, and the user sees what the agent proposed, also when the file changed since.
- **An image in an answer is the path of a file.** The bytes stay out of Lua and of the client messages. The core refuses a path that is no image, so the user can correct the answer. `mark` is the part of the text that stands for the image. Without it, the agent could not tell which image a text with several of them means.
- **The key of an extension works in a text field of a form.** `insert` goes to the text field that has the focus, and its `image` names the file that the text stands for. So `clipboard` needs no rule in the core or in a client.

### Forms in the background

- **`den.ui.form(form, {background = fn})` returns at once**, and den calls `fn` with the result when the form is over. The form belongs to no turn: a cancelled turn leaves it open, and `cancel` on the form stops no turn. The message `form` has `background`.
- **den closes it at the same events as any other form, and the extension opens it again.** The extension keeps the form in a record, and reads that in `session_start` and `branch`. So the log is the only place that knows what is open, and the form follows the branch. The core keeps no list of its own.
- **A change of the session waits for `fn`.** An answer that came right before it is then in the log of the right session.
- **The answer and its mark are one line of the log**, with the `record` of `den.prompt` ([ADR 0014](0014-records-of-extensions.md)). So an answer arrives once, also after a crash.
- **The client says apart whether it shows them**: `CoreOptions.backgroundForms`, and `den.ui.shows_forms({background = true})`. Today only the TUI does.
- **In the TUI, such a form never opens by itself.** A row above the input names it, and Alt+A opens it or sets it aside. See [DESIGN.md](../../DESIGN.md).

## How it maps to ACP

`den acp` does not use this yet.

| Form | Elicitation |
|---|---|
| `title`, `prompt` | `message`, and the `title` and `description` of the field |
| A question | A field with the `id` as its name: a string with `oneOf`, or with `multiple` an array of them |
| An option | `const`, `title` and `description`. The text of a preview can join the description. |
| `own` | A second, optional text field |
| `submit`, `decline`, `cancel` | `accept`, `decline`, `cancel` |

No question is a required field, because a form can have open questions. Notes, images and `clarify` have no place there, and a client leaves them out.

## Rejected options

- **The JSON Schema of ACP as the form of den.** It has no place for previews, notes and the mark of a recommendation, and own words would need a field whose name tells what it belongs to.
- **An extension draws the form.** Each client would need code of the extension. Custom overlays stay out of the API.
- **The client message `session` says that it can show forms.** Extensions load before the first message, and the answer could change in a session.
- **A background form opens when the input is empty.** The user can be about to type, and could not write to the agent before an answer.
- **The core saves and restores open forms.** It would also have to know what the answer is for, and when it reached the model.
- **An answer `closed` as a fourth action.** Each extension would have to handle it. With `cancel` it does the right thing without knowing.
- **Forms in the event log.** The tool call and its result are there already.

## Consequences

- An extension must handle own words and a missing answer, also when its own question looks closed.
- A form that opens during a turn belongs to that turn, as a process does, except one in the background.
- Two dens with the same session each show the form. Each is a branch of its own in the log, so each conversation gets the answer that the user gave there.
- `/fork` copies the record of an open form in the background. So the original and the copy each show the form, and each can get an answer.
- A `session_start` handler that waits for a form holds the start of den. It has to ask in a task.
- An open form is lost at the exit. An extension that wants it back writes a record ([ADR 0014](0014-records-of-extensions.md)).
