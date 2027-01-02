---@meta
-- The types of `den.test` for the Lua language server. den never runs this file: test.lua has the code.

---@class den.test.Options
---@field files? table<string, string> Files that exist before the extension loads, by path. "~/" is the home directory.
---@field env? table<string, string|den.Null> Variables. den.json.null removes one, such as HOME.
---@field settings? table<string, any> Values of the options in extension.json
---@field interactive? boolean As in the TUI. Default: as in `den -p`.
---@field forms? boolean The client can show forms, as the TUI. Default: as in `den -p`.
---@field terminal? boolean Whether den owns the terminal. Default: the value of interactive.
---@field provider? string Who answers. Default: "echo", which plays test.replies.
---@field timeout? number Milliseconds. Default: 30000.

---@class den.test.Reply
---@field text? string
---@field thinking? string
---@field tool_calls? {id: string, name: string, input: table}[]
---@field usage? {input?: integer, output?: integer, cache_read?: integer, cache_write?: integer, model?: string}

---@class den.test.FormAnswer
---@field action? "submit"|"decline"|"cancel" Default: "submit"
---@field answers? table<string, {values?: string[], own?: den.Words, note?: den.Words, option_notes?: table<string, den.Words>}> By the id of the question
---@field clarify? boolean
---@field reason? "cancelled" Cancels the turn in place of an answer, for a form that opens in test.prompt

---Defines a test. Its name is unique in the file.
---@class den.test
---@overload fun(name: string, run: fun())
---@overload fun(name: string, options: den.test.Options, run: fun())
local test = {}

---Calls a tool of the extension. An error in it is a result with is_error. No event handler runs, except for the calls
---that the tool makes with call.run.
---@param name string
---@param input? table
---@return den.ToolResult
function test.tool(name, input) end

---Sends an event to the handlers of the extension and returns what their answers combine to.
---@param name string
---@param data? table What the handlers get. den adds nothing to it.
---@return any
function test.event(name, data) end

---Runs /name and returns its text, or its list as data: {title, empty, rows, actions}. Raises when it fails.
---@param name string
---@param args? string
---@return any
function test.command(name, args) end

---Presses a key on a row of the list that test.command(name) gave last. Returns the text of the action, and the list
---after it. Raises when the action fails.
---@param name string
---@param key string Such as "enter" or "ctrl+x"
---@param id string|number The id of the row
---@return string? text
---@return table list
function test.action(name, key, id) end

---Adds replies of the model, one for each call of it.
---@param replies den.test.Reply[]
function test.replies(replies) end

---Adds answers of the user to forms, one for each form in the order in which they open. Needs the option `forms`.
---@param answers den.test.FormAnswer[]
function test.answers(answers) end

---Sends a prompt, waits for the end of the turn and returns the last text of the model. Raises when the turn or an
---event handler in it fails.
---@param text string
---@return string
function test.prompt(text) end

---The messages of one type that den sent to its client, oldest first.
---@param type string Such as "status", "widget", "prompt", "tool_output" or "error"
---@return table[]
function test.messages(type) end

---Writes a file.
---@param path string
---@param text string
function test.write(path, text) end

---The text of a file, or nil when there is none.
---@param path string
---@return string?
function test.read(path) end

---Calls `check` until it returns a value that is not nil or false, for at most 5 seconds.
---@generic T
---@param check fun(): T?
---@return T
function test.wait(check) end

---Checks that two values are equal, tables by their content.
---@param actual any
---@param expected any
function test.equal(actual, expected) end

---Checks that a text has a part.
---@param text any
---@param part string
function test.contains(text, part) end

---Checks that `run` raises an error, with `part` in its message. Returns the message.
---@param run fun()
---@param part? string
---@return string
function test.fails(run, part) end

return test
