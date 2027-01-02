---@meta
-- The types of `den` for the Lua language server. den never runs this file: prelude.lua has the code.
-- docs/extensions.md explains it all, and test/guide_test.lua compares the three.

-- den.http is a function with fields: den.http(), den.http.open() and den.http.serve().
---@diagnostic disable: inject-field

---What den gives to an extension.
---@class den
den = {}

---------------------------------------------------------------- common types

---A name follows the theme of the user. A text such as "#ff9f43" is a fixed color.
---@alias den.Color "accent"|"good"|"warning"|"bad"|"info"|"dim"|string

---@alias den.Level "off"|"minimal"|"low"|"medium"|"high"|"xhigh"

---Stands for JSON null.
---@class den.Null

---An image that den stored: den.fs.image makes it. It never holds the bytes.
---@class den.Image
---@field id string
---@field media_type string
---@field bytes? integer The size of the file
---@field width? integer
---@field height? integer

---@class den.TextBlock
---@field type "text"
---@field text string

---@class den.ToolCallBlock
---@field type "tool_call"
---@field id string
---@field name string
---@field input table

---@class den.ToolResultBlock
---@field type "tool_result"
---@field id string The id of the tool call
---@field content string
---@field is_error boolean
---@field images? den.Image[]

---@class den.UserMessage
---@field role "user"
---@field content den.TextBlock[]

---@class den.AssistantMessage
---@field role "assistant"
---@field content (den.TextBlock|den.ToolCallBlock)[]

---@class den.ToolMessage
---@field role "tool"
---@field content den.ToolResultBlock[]

---@alias den.Message den.UserMessage|den.AssistantMessage|den.ToolMessage

---------------------------------------------------------------- tools, commands and keys

---A call of another tool.
---@class den.InnerCall
---@field name string The name of the tool
---@field input? table

---What another tool gave. A tool can return it as its own result.
---@class den.InnerResult: den.ToolResult
---@field content string
---@field is_error boolean Also true when a handler blocked the call, or there is no such tool
---@field images? den.Image[]

---@class den.ToolCall
---@field id string
---@field parent? string The id of the tool call that made this one. Nil: the model made it.
---@field output fun(text: string) Shows a part of the output while the tool runs. The model does not get it.
---@field run fun(name: string, input?: table): den.InnerResult Calls another tool. Raises after a cancel. Needs `tools`.
---@field run_all fun(calls: den.InnerCall[]): den.InnerResult[] Makes several calls at the same time. The results have the same order. Raises after a cancel. Needs `tools`.

---@class den.ToolResult
---@field content? string What the model gets
---@field is_error? boolean
---@field images? den.Image[]
---@field record? table Only of a tool: comes back in `records`, as from den.record. The model does not get it.

---The words for a count of calls: `verb = "searched the web", one = "time", many = "times"` gives "Searched the web 2 times".
---@class den.ToolWords
---@field verb string
---@field one string The noun for one call
---@field many string The noun for several calls

---@class den.ToolSpec
---@field name string
---@field description? string Tells the model what the tool does and when to use it
---@field parameters? table The JSON Schema of the input
---@field deferred? string The group of a deferred tool, such as the name of a server. The request leaves it out while the model has a tool with `finds_deferred`.
---@field finds_deferred? boolean Whether the tool finds and calls deferred tools for the model
---@field words? den.ToolWords How the user sees a count of calls. The model does not get it.
---@field subject? string|string[] What a call shows after the name of the tool, such as "{query}": a template, or several. `{name}` is the first line of that argument. The first template whose arguments are all there wins.
---@field top_level? boolean Whether the calls always show at the left edge of their group, and no count has them. The user can change it in /settings.
---@field open? boolean Whether the result of a top-level call starts open
---@field run fun(input: table, call: den.ToolCall): string|den.ToolResult|nil

---Registers a tool for the model. An error in `run` becomes a result with is_error.
---@param spec den.ToolSpec
function den.tool(spec) end

---Takes away a tool that this extension registered. No error when there is none.
---@param name string
function den.remove_tool(name) end

---The tools of every extension that `call.run` can call now, sorted by name. Does not work while the extension loads.
---@return den.ToolInfo[]
function den.tools() end

---The deferred tools of `group`, or of all groups, after the handlers of `deferred_tools` ran. The second list has their
---notes, such as why tools are missing. Does not work while the extension loads.
---@param group? string
---@return den.ToolInfo[] tools
---@return string[] notes
function den.deferred_tools(group) end

---Whether the user cancelled the running turn. Does not work while the extension loads.
---@return boolean
function den.cancelled() end

---@class den.Choice
---@field value string|number
---@field description? string One line for the completion popup

---@alias den.Choices string[]|number[]|den.Choice[]|(string|number|den.Choice)[]

---@class den.Argument All that follows the name of a command or a subcommand.
---@field name string One word. The user sees <name>, or [name] when it is not required.
---@field description string One line for the completion popup
---@field required? boolean den refuses the command without it
---@field choices? den.Choices|fun(): den.Choices The only values that it can have. Without choices, it is free text.

---@class den.Subcommand
---@field name string One or several words, such as "refresh all". The longest match wins.
---@field description string One line for the completion popup
---@field run fun(argument: string): string|den.List|nil Gets "" when the user gave no argument. What it returns shows to the user.
---@field argument? den.Argument

---@class den.ListRow: den.WidgetRow
---@field id string|number
---@field group? string The heading over the rows of this group

---@class den.Action
---@field key string "enter", or "ctrl+" with a letter that den does not use: b, d, f, g, l, n, r, x or y. Use ctrl+d to delete the row and ctrl+x to stop it.
---@field label string What it does, for the top line of the list
---@field run fun(id: string): string? Gets the id of the marked row. A text that it returns shows as a page.
---@field confirm? boolean Whether the user must press the key twice. Set it for an action that deletes.

---A menu of rows. After each action den runs the command again for the new rows.
---@class den.List
---@field title string
---@field rows? den.ListRow[]
---@field actions? den.Action[]
---@field empty? string What shows when there are no rows

---@class den.CommandOptions
---@field description? string One line for the completion popup
---@field inline? boolean Completes the command inside a prompt too. den does not run it there: read the text in a "prompt" handler.
---@field argument? den.Argument What the user can type after the name. Without it and `subcommands`, nothing.
---@field subcommands? den.Subcommand[] In place of `argument`, for a command that does several things. `run` of the command is then for the name alone.

---Registers the command /name. `run` gets the argument, or "" without one. A text or a list that it returns shows to
---the user.
---den completes what you declare and refuses the rest.
---@param name string
---@param run fun(argument: string): string|den.List|nil
---@param opts? den.CommandOptions
function den.command(name, run, opts) end

---@class den.KeyOptions
---@field action? string The name in keybindings.json. Default: "<extension>.<key>".
---@field description? string One line for /keys

---Runs `run` when the user presses the key, also during a turn.
---@param key string "ctrl+", "alt+" or "ctrl+alt+", then a small letter or a digit
---@param run fun()
---@param opts? den.KeyOptions
function den.key(key, run, opts) end

---------------------------------------------------------------- providers

---@class den.ToolSchema
---@field name string
---@field description string
---@field parameters? table

---@class den.ToolInfo: den.ToolSchema
---@field deferred? string The group of a deferred tool
---@field finds_deferred? boolean

---@class den.Request
---@field system string The system prompt
---@field messages den.Message[]
---@field tools den.ToolSchema[] Empty for a summary
---@field purpose "turn"|"compact" "compact" asks for a summary of the conversation
---@field model? string Nil: use the default of the provider
---@field level den.Level How much the model reasons. Map it to what your API takes.

---@class den.emit.Text
---@field type "text"|"thinking"
---@field text string The next piece

---@class den.emit.ToolCall
---@field type "tool_call"
---@field id? string
---@field name string
---@field input? table

---The size of the context is the sum of the four counts.
---@class den.emit.Usage
---@field type "usage"
---@field input? integer Tokens that the cache did not serve
---@field output? integer
---@field cache_read? integer
---@field cache_write? integer
---@field context_window? integer The window of the model in use
---@field model? string The model that answered

---@class den.emit.Stop
---@field type "stop"
---@field reason? string Such as "end_turn", "tool_use" or "max_tokens"

---@alias den.Emit den.emit.Text|den.emit.ToolCall|den.emit.Usage|den.emit.Stop

---@class den.Model
---@field id string
---@field name? string
---@field context_window? integer

---@class den.ProviderSpec
---@field name string
---@field context_window? integer Used until den knows the window of the model
---@field stream fun(request: den.Request, emit: fun(event: den.Emit))
---@field models? fun(): den.Model[] The models that the user can choose

---Registers a provider: what sends the conversation to a model.
---@param spec den.ProviderSpec
function den.provider(spec) end

---------------------------------------------------------------- events

---@class den.event.session_start
---@field session_id string
---@field cwd string
---@field data_dir string Where den keeps its files
---@field interactive boolean Whether someone drives the session, and den goes on after a turn. False in `den -p`.
---@field terminal boolean Whether den owns the terminal, as in the TUI. False in `den -p`; an older den does not send it.
---@field tools? string[] The names of `--tools`, the only tools of this den. Nil: all.
---@field resumed boolean Whether the session goes on: /resume, /fork, /reload, --continue
---@field provider? string
---@field model? string
---@field level den.Level
---@field history den.Message[] Empty for a new session
---@field records table[] What this extension wrote with den.record, oldest first
---@field reloaded? boolean true after /reload

---@class den.event.prompt
---@field text string

---@class den.PromptAnswer
---@field text string Replaces the prompt
---@field note? string What clients show of the change, such as "skill grilling"
---@field received? boolean Clients show the text as a message that the extension received

---@class den.event.before_turn
---@field prompt string
---@field name? string The session name
---@field first_prompt? string The first prompt that the user typed in this session
---@field sent string[] The messages of this extension that the model still has, oldest first

---@class den.TurnMessage
---@field message string Text for the model after this prompt. It stays there in later turns.

---@class den.SystemPart
---@field title string What /context shows, such as the path of a file
---@field text string Joins the system prompt

---@class den.SystemParts
---@field parts den.SystemPart[] In the order of the system prompt, which has a blank line between them

---@class den.event.before_reply
---@field used integer Tokens in the context
---@field limit integer The size of the context, 0 when den does not know it
---@field compact_at integer The tokens at which den compacts
---@field sent string[] The messages of this extension that the model still has, oldest first

---@class den.SteeringMessage
---@field message string Text for the model at this point of the turn. The user sees it in the transcript.
---@field label? string Its title in the transcript, such as why it was sent. Default: the name of the extension

---@class den.event.steer
---@field prompt string

---@class den.event.tool_call
---@field id string
---@field name string
---@field input table
---@field parent? string For a call that a tool made: the id of the call of that tool

---@class den.Block
---@field block string The reason, which the model gets

---@class den.event.tool_output
---@field id string The id of the tool call
---@field text string

---@class den.event.tool_result
---@field id string
---@field name string
---@field parent? string For a call that a tool made: the id of the call of that tool
---@field content string
---@field is_error boolean
---@field images? den.Image[]

---@class den.event.deferred_tools
---@field group? string The group that a tool asks for. Nil: all.

---@class den.event.before_compact
---@field used integer Tokens in the context
---@field limit integer The size of the context
---@field manual boolean Whether the user asked, with /compact
---@field messages den.Message[] All that the model has

---@class den.Compaction
---@field summary? string The summary. Without it, the model writes one.
---@field keep? integer The number of the first message that stays, not one with the role "tool". One more than there are: none stays.

---@class den.event.compact
---@field summary string
---@field messages den.Message[] What the summary replaces
---@field from string The id of the first entry in the session file that it replaces
---@field to string The id of the last one

---@class den.event.branch
---@field session_id string
---@field history den.Message[]
---@field records table[]

---@class den.event.stop
---@field text? string The last reply, nil after a failed turn
---@field error? string Why the turn failed

---@class den.event.shutdown
---@field reason "quit"|"signal"|"reload"

---@class den.event.model
---@field provider? string
---@field model? string Nil: the default of the provider
---@field level den.Level
---@field context_window? integer

---@class den.event.meter
---@field used integer Tokens in the context
---@field limit integer The size of the context, 0 when den does not know it

---@class den.OnOptions
---@field preview? boolean Only for "before_turn": the handler changes nothing, so /context may run it before the first turn
---@field block_on_error? boolean Only for "tool_call": when the handler fails, den stops the call

---Registers a handler of an event.
---@overload fun(event: "session_start", handler: fun(event: den.event.session_start))
---@overload fun(event: "prompt", handler: fun(event: den.event.prompt): string|den.PromptAnswer|nil)
---@overload fun(event: "before_turn", handler: (fun(event: den.event.before_turn): string|den.SystemParts|den.TurnMessage|nil), opts?: den.OnOptions)
---@overload fun(event: "before_reply", handler: fun(event: den.event.before_reply): den.SteeringMessage?)
---@overload fun(event: "steer", handler: fun(event: den.event.steer))
---@overload fun(event: "tool_call", handler: (fun(event: den.event.tool_call): den.Block?), opts?: den.OnOptions)
---@overload fun(event: "tool_output", handler: fun(event: den.event.tool_output): string?)
---@overload fun(event: "tool_result", handler: fun(event: den.event.tool_result): den.ToolResult?)
---@overload fun(event: "deferred_tools", handler: fun(event: den.event.deferred_tools): string?)
---@overload fun(event: "before_compact", handler: fun(event: den.event.before_compact): den.Compaction|false|nil)
---@overload fun(event: "compact", handler: fun(event: den.event.compact): string?)
---@overload fun(event: "branch", handler: fun(event: den.event.branch))
---@overload fun(event: "stop", handler: fun(event: den.event.stop))
---@overload fun(event: "shutdown", handler: fun(event: den.event.shutdown))
---@overload fun(event: "model", handler: fun(event: den.event.model))
---@overload fun(event: "meter", handler: fun(event: den.event.meter))
function den.on(event, handler, opts) end

---------------------------------------------------------------- the session

---@class den.PromptOptions
---@field label? string What clients show in place of a long text
---@field note? string The title to show when the text is an addition, such as "skill grilling"
---@field request? string With `note`: the part of the text that the user typed
---@field session? string The id of the session that the prompt is for
---@field record? table Comes back in `records` once the prompt is in the conversation. Never write a secret.
---@field starts_turn? boolean false: the prompt joins the running turn or the next one. Default: true.

---Sends a prompt, as the user does. Returns at once. Needs `prompt`.
---@param text string
---@param opts? den.PromptOptions
function den.prompt(text, opts) end

---@class den.session
den.session = {}

---@class den.SessionSpec
---@field model? string "<provider>/<model>". Without it: the model of now
---@field level? den.Level Without it: the level of now
---@field parent? string The id of the session under which /resume shows the new one
---@field record? table Comes back in `records` of "session_start" in the new session. Never write a secret.
---@field prompt? string The first prompt, as if the user typed it, such as "/skill:tdd fix it"
---@field message? string A text for the model after the prompt. Without a prompt, it starts the turn.
---@field label? string The title of the message in the transcript. Default: the name of the extension

---Opens a new session in place of this one and returns its id. Works only in a command that the user runs, once.
---After an error the old session is still open. den sends the prompt when the command ended. Needs `session.open`.
---@param spec den.SessionSpec
---@return string
function den.session.open(spec) end

---The conversation of the open session, as the model has it now. Empty before the first prompt.
---@return den.Message[]
function den.session.history() end

---The text of a session file, one JSON entry per line, with the `data` of each image empty. The last line can be cut.
---Raises when it cannot read the file. Needs `fs` or `fs:cwd`.
---@param path string
---@return string
function den.session.read(path) end

---The sessions of all projects, and their trash. Needs `sessions`. Raises an error while another den does the same.
---@class den.sessions
den.sessions = {}

---@class den.GroupedSession
---@field id string
---@field label? string The name, or the first line of the first prompt
---@field cwd? string
---@field used integer When its file changed last, as from `den.now()`
---@field parent? string The id of its original, or of the session that started it
---@field kind? "fork"|"subagent"

---An original with its forks, its subagents and the sessions opened under it
---@class den.SessionGroup
---@field id string
---@field used integer When one of its sessions changed last
---@field open boolean Whether a den has one of its sessions open
---@field sessions den.GroupedSession[] The original first

---@class den.TrashedGroup
---@field id string Not the one that it had before
---@field trashed integer When it came to the trash
---@field used integer
---@field sessions den.GroupedSession[]

---@class den.CleanupResult
---@field done string[] The ids of the groups that moved, or that are gone
---@field kept table<string, string> The reason for each other one, by id

---The groups, the one used last first.
---@return den.SessionGroup[]
function den.sessions.groups() end

---Moves whole groups to the trash. One that is open, or was used since `unused_since`, stays.
---@param ids string[]
---@param unused_since integer
---@return den.CleanupResult
function den.sessions.trash(ids, unused_since) end

---The groups in the trash, the newest first.
---@return den.TrashedGroup[]
function den.sessions.trashed() end

---Puts a group of the trash back. It counts as used now. Never overwrites: after an error, nothing moved.
---@param id string
function den.sessions.restore(id) end

---⚠ Deletes groups of the trash for good. One that came or changed since `unused_since`, or that is open, stays.
---@param ids string[]
---@param unused_since integer
---@return den.CleanupResult
function den.sessions.delete(ids, unused_since) end

---Writes a table with names into the session file, for this extension only. It comes back in `records` of
---"session_start" and "branch". Never write a secret.
---@param data table
function den.record(data) end

---@class den.NameOptions
---@field session? string The id of the session that the name is for

---Names the session, unless it has a name. Returns whether it did.
---@param text string
---@param opts? den.NameOptions
---@return boolean
function den.name(text, opts) end

---@class den.SettingDeclaration
---@field type? "bool"|"text"|"number"|"choice"|"model"|"list"|"numbers"|"secret" Leave it out only to give `choices` alone
---@field label? string
---@field description? string
---@field default? any Every type except "secret" needs it
---@field choices? string[] For "choice", and the names of "list" and "numbers"
---@field from? "extensions"|"providers" For "list" and "numbers": den gives the names
---@field min? integer For "number" and "numbers"
---@field max? integer For "number" and "numbers"

---The value of an option that `settings` in extension.json declares. With `declaration`, it declares the option
---first, which works only while the extension loads. With only `choices`, it gives the names for a "list" or "numbers"
---of extension.json. The value of a "list" has the names that are off.
---@param key string
---@param declaration? den.SettingDeclaration
---@return any
function den.setting(key, declaration) end

---The secrets of every extension, by "<extension>.<key>". Needs `secrets`.
---@return table<string, string>
function den.secrets() end

---------------------------------------------------------------- the screen

---@class den.ui
den.ui = {}

---@class den.StatusOptions
---@field position? "left"|"right" Items with `left`, the default, come before those with `right`
---@field color? den.Color

---Shows a short text at the bottom of the sidebar, or in the last line. Nil removes it.
---@param id string
---@param text? string
---@param opts? den.StatusOptions
function den.ui.status(id, text, opts) end

---@class den.WidgetValue
---@field text string|number
---@field color? den.Color

---@class den.WidgetRow
---@field mark? string One sign before the label, in `color`
---@field label? string|number
---@field cut? "start"|"end" Which end of a long label goes
---@field values? (string|number|den.WidgetValue)[] What stands at the right end
---@field color? den.Color
---@field bar? number A bar, 0 to 1
---@field since? number A time of den.now(): shows the time that passed

---@class den.Widget
---@field title string
---@field count? string|number Stands beside the title
---@field summary? string The short text for a narrow screen
---@field color? den.Color
---@field replaces? string The id of the status item that hides while the widget shows
---@field rows? den.WidgetRow[] At most 50. Without rows the widget does not show.

---Shows a titled block of rows in the sidebar. Nil removes it.
---@param id string
---@param widget? den.Widget
function den.ui.widget(id, widget) end

---@class den.LoadedItem
---@field name string
---@field from? string The directory or file that it comes from

---Tells the user what this extension loaded. It shows when a new session starts and after /reload, so call it in
---`session_start`. Nil or an empty list removes the names.
---@param kind string One word, such as "skills"
---@param names? (string|den.LoadedItem)[]
function den.ui.loaded(kind, names) end

---Tells den that the list of a command of this extension changed. When the user has it open, den runs the command again.
---@param name string The name of the command
function den.ui.list_changed(name) end

---Puts text at the cursor of the text field that has the focus: the input, or that of a form.
---@param text string
---@param opts? {image: string?} image: the path of the image that the text stands for. An answer of a form then has it.
function den.ui.insert(text, opts) end

---Whether the client can show a form. It stays the same while den runs.
---@param opts? {background?: boolean} background: whether it can show one in the background
---@return boolean
function den.ui.shows_forms(opts) end

---@class den.Preview What the user sees beside an option
---@field text string Shows also in place of an image that the client cannot show
---@field image? string The path of an image. Needs `fs` or `fs:cwd`.

---@class den.FormOption
---@field value string What the answer has
---@field label? string What the user sees. Default: the value.
---@field description? string
---@field recommended? boolean A mark. The user still has to choose.
---@field preview? den.Preview

---@class den.Question
---@field id string
---@field label? string A short name for the question
---@field prompt string The question itself
---@field multiple? boolean Whether the user can choose several options
---@field options den.FormOption[]

---@class den.Form
---@field title? string
---@field questions den.Question[]

---@class den.Words What the user wrote. One of the two can be missing.
---@field text? string
---@field images? den.WordsImage[]

---@class den.WordsImage
---@field path string
---@field mark? string The part of the text that stands for the image

---@class den.Answer
---@field values string[] The chosen options. Empty when the user chose none.
---@field own? den.Words The answer in the user's own words
---@field note? den.Words
---@field option_notes? table<string, den.Words> By the value of the option, also of one that is not chosen

---@class den.FormResult
---@field action "submit"|"decline"|"cancel" "decline": go on without an answer. "cancel": the turn stops.
---@field answers? table<string, den.Answer> Only for "submit", by the id of the question. A question without an answer is missing.
---@field clarify? boolean The user wants an explanation first
---@field closed? boolean den closed the form, not the user
---@field reason? "cancelled"|"reload"|"session"|"exit" Only with `closed`. "cancelled": the turn was cancelled. "session": the user went to another session, or to another point of /tree.

---Asks the user and waits for the end of the form. Raises when the client cannot show forms. Never ask for a secret.
---In `session_start`, call it inside den.task.
---With `background`, it returns nil at once, and no turn waits for the form. den calls the function when the form is over.
---@param form den.Form
---@param opts? {background?: fun(result: den.FormResult)}
---@return den.FormResult
function den.ui.form(form, opts) end

---Shows the user a PNG, JPEG, GIF or WebP file at this place of the conversation, and returns its absolute path. The
---model gets nothing of it. Raises when the file is missing, no image or larger than 50 MB. Needs `fs` or `fs:cwd`.
---@param path string
---@param text? string What the image shows, in one line, for a client without images. Default: the path.
---@return string
function den.ui.image(path, text) end

---@class den.BandStyle
---@field background? den.Color
---@field color? den.Color

---@class den.CodeStyle
---@field color? den.Color

---@class den.ReplyStyle
---@field time? boolean False hides the line with the time
---@field color? den.Color

---@class den.Style
---@field prompt? den.BandStyle The band of each sent prompt
---@field code? den.CodeStyle
---@field reply? den.ReplyStyle The line after each turn
---@field tool? den.BandStyle The band of each group of tools

---Changes parts of the look. A section replaces the same section of earlier calls.
---@param style den.Style
function den.ui.style(style) end

---------------------------------------------------------------- files

---@class den.fs
den.fs = {}

---Reads a file as text. Raises when it cannot. Needs `fs` or `fs:cwd`.
---@param path string
---@param opts? {max_bytes?: integer} max_bytes: read only the start of the file, and never cut a character
---@return string
function den.fs.read(path, opts) end

---Creates or replaces a file, with its directories. Needs `fs` or `fs:cwd`.
---@param path string
---@param content string
function den.fs.write(path, content) end

---@class den.DirectoryEntry
---@field name string
---@field type "dir"|"file"

---The entries of a directory, sorted by name. Needs `fs` or `fs:cwd`.
---@param path string
---@return den.DirectoryEntry[]
function den.fs.list(path) end

---Stores a copy of a PNG, JPEG, GIF or WebP image for the model. Nil when the file is missing or no image.
---Needs `fs` or `fs:cwd`.
---@param path string
---@return den.Image?
function den.fs.image(path) end

---Writes a temp file that only the user can read, and returns its path. den deletes it. Needs `fs` or `fs:cwd`.
---@param name string Letters, digits, ".", "_" and "-"
---@param content string
---@return string path
function den.fs.temp(name, content) end

---------------------------------------------------------------- processes

---@class den.proc
den.proc = {}

---@class den.SpawnSpec
---@field cmd string
---@field args? (string|number)[]
---@field cwd? string
---@field env? table<string, string|number|den.Null> den.json.null removes a variable
---@field timeout? number Milliseconds
---@field lines? boolean Each event is one line, without its line end
---@field background? boolean A cancel of the turn does not kill it

---A piece of output, or the end: then `exit` is set and `stream` and `data` are nil.
---@class den.ProcessEvent
---@field stream? "stdout"|"stderr"
---@field data? string
---@field exit? integer
---@field killed? boolean
---@field timed_out? boolean

---@class den.ProcessExit
---@field exit integer
---@field killed boolean
---@field timed_out boolean

---@class den.Process
---@field id integer
---@field pid integer
local Proc = {}

---Waits for the next event. Start to read at once: den drops unread output when the process ends.
---@return den.ProcessEvent
function Proc:read() end

---Writes text to stdin.
---@param data string
function Proc:write(data) end

function Proc:close_stdin() end

---Kills the process and its children, and waits for the exit.
function Proc:kill() end

---Waits for the exit. The output that nobody read is lost.
---@return den.ProcessExit
function Proc:wait() end

---Reads to the end.
---@return string stdout
---@return string stderr
---@return den.ProcessExit exit
function Proc:collect() end

---Starts a process without a shell. Needs `proc`.
---@param spec den.SpawnSpec
---@return den.Process
function den.proc.spawn(spec) end

---The full path of a program on PATH, or nil. Needs `proc`.
---@param cmd string
---@return string?
function den.proc.which(cmd) end

---------------------------------------------------------------- http

---@class den.HttpRequest
---@field url string
---@field method? string Default: "GET"
---@field headers? table<string, string|number>
---@field body? string|table A table goes as JSON
---@field timeout? number Milliseconds for the whole request. Default: 30000.

---@class den.HttpStreamRequest: den.HttpRequest
---@field idle_timeout? number In place of timeout: the milliseconds without any data after which the request ends

---@class den.HttpResult
---@field status integer
---@field body string

---Sends a request and returns the whole answer. Raises on a network error or the timeout. Needs `http`.
---@param request den.HttpRequest
---@return den.HttpResult
function den.http(request) end

---@class den.HttpStream
---@field status integer
---@field headers table<string, string> The names are in lower case
local Response = {}

---The next piece of the body, or nil at its end.
---@return string?
function Response:read() end

---Ends the request. You can call it twice.
function Response:close() end

---Sends a request and returns when the headers are there. Needs `http`.
---@param request den.HttpStreamRequest
---@return den.HttpStream
function den.http.open(request) end

---@class den.ServerRequest
---@field method string
---@field path string Starts with "/", without the prefix of the server
---@field query string Without "?"
---@field headers table<string, string> The names are in lower case
---@field body string
local Request = {}

---@class den.ResponseHead
---@field status? integer Default: 200
---@field headers? table<string, string|number>

---Sends the status and the headers. Call it once, before write.
---@param head? den.ResponseHead
function Request:respond(head) end

---Sends a piece of the body. Raises when the client is gone.
---@param text string
function Request:write(text) end

---Ends the answer.
function Request:finish() end

---@class den.ServerSpec
---@field handler fun(request: den.ServerRequest)

---@class den.Server
---@field url string "http://127.0.0.1:<port>/<secret prefix>"
---@field close fun(self: den.Server)

---Starts a web server that only this computer can reach. Needs `http.serve`.
---@param spec den.ServerSpec
---@return den.Server
function den.http.serve(spec) end

---------------------------------------------------------------- JSON

---@class den.json
---@field null den.Null
den.json = {}

---An empty table becomes {}. den.json.decode("[]") gives a table that stays a list.
---@param value any
---@return string
function den.json.encode(value) end

---A null in an object reads as nil, a null in a list as den.json.null. Raises when the text is no JSON.
---@param text string
---@return any
function den.json.decode(text) end

---------------------------------------------------------------- the rest

---The operating system: "linux", "macos" or "windows".
---@return string
function den.platform() end

---The path of the den that runs.
---@return string
function den.executable() end

---The working directory of the session.
---@return string
function den.cwd() end

---The local date, such as "2026-12-30".
---@return string
function den.date() end

---Milliseconds since 1970.
---@return integer
function den.now() end

---Waits. Other work of the extension goes on meanwhile.
---@param ms number
function den.sleep(ms) end

---Runs `run` on its own and returns at once. It can go on after the turn, until /reload or the exit of den.
---@param run fun()
function den.task(run) end

---Reads an environment variable, or all of them without a name. Needs `env`.
---@overload fun(): table<string, string>
---@param name string
---@return string?
function den.env(name) end

---Loads a module: of this extension, of lib/ of its collection, or "den.<name>". Needs no capability.
---@param name string "text.cut" is the file text/cut.lua
---@return any
function require(name) end
