# Write an extension

An extension is a directory with a manifest and Lua files. It adds tools, commands, keys, providers, widgets or event handlers to den. You need only the `den` binary: no Dart and no source of den.

den runs every example on this page in its own tests. The page has these parts:

- [Your first tool](#your-first-tool)
- [The manifest](#the-manifest)
- [How den runs your code](#how-den-runs-your-code)
- [Functions and capabilities](#functions-and-capabilities)
- [Tools](#tools)
- [Commands and keys](#commands-and-keys)
- [Events](#events)
- [Messages and content blocks](#messages-and-content-blocks)
- [Providers](#providers)
- [Status items, widgets, images and style](#status-items-widgets-images-and-style)
- [Forms](#forms)
- [Files](#files)
- [Processes](#processes)
- [HTTP](#http)
- [Modules](#modules)
- [Collections](#collections)
- [Tests](#tests)
- [Editor types](#editor-types)
- [Publish](#publish)
- [When den changes](#when-den-changes)

## Your first tool

Make a tool, test it and use it in den:

1. Make the extension:

   ```bash
   den new shout
   ```

   The new directory `shout` has a tool that works, a test, and the types for your editor. `den new` never changes a file that exists.

2. Look at the manifest, `shout/extension.json`:

   ```json
   {
     "$schema": "https://raw.githubusercontent.com/saifymatteo/den/main/schemas/extension.schema.json",
     "name": "shout",
     "description": "Tool: writes a text in capital letters",
     "version": "0.1.0"
   }
   ```

3. Look at the code, `shout/init.lua`. Your own tool goes here:

   ```lua
   den.tool({
     name = "shout",
     description = "Write a text in capital letters. Use it when the user wants to shout.",
     parameters = {
       type = "object",
       properties = {
         text = { type = "string", description = "The text to shout" },
       },
       required = { "text" },
     },
     run = function(input)
       if type(input.text) ~= "string" or input.text == "" then error("shout: text is required", 0) end
       return input.text:upper() .. "!"
     end,
   })
   ```

4. Look at the test, `shout/test/shout_test.lua`:

   ```lua
   local test = require("den.test")

   test("shouts the text", function()
     test.equal(test.tool("shout", { text = "hi" }).content, "HI!")
   end)

   test("needs a text", function()
     local result = test.tool("shout", {})
     test.equal(result, { content = "shout: text is required", is_error = true })
   end)

   test("the model shouts", function()
     test.replies({
       { tool_calls = { { id = "1", name = "shout", input = { text = "hi" } } } },
       { text = "Done." },
     })
     test.equal(test.prompt("Shout hi"), "Done.")
     test.equal(test.messages("tool_result")[1].content, "HI!")
   end)
   ```

5. Run the test. It needs no model:

   ```bash
   den test ./shout
   ```

   ```text
   shout/test/shout_test.lua
     ok    shouts the text
     ok    needs a text
     ok    the model shouts

   3 passed, 0 failed
   ```

6. Start den with the extension, and ask it to shout something:

   ```bash
   den --extension ./shout
   ```

7. After each change of a file, type `/reload` in den. The session goes on.

To load the extension each time den starts, do one of these:

- Put its directory, or a link to it, into `~/.den/extensions`.
- Run `den install ./shout`. It adds the path to `extensions` in `~/.den/settings.json`.

Both load it in place, so `/reload` works there too.

## The manifest

`extension.json` is one JSON object. With the line `$schema` that `den new` writes, your editor completes the fields and marks mistakes. `collection.json` can have such a line too: its address ends with `collection.schema.json`.

| Field | Meaning |
|---|---|
| `name` | Required. Small letters, digits, `-` and `_`. It starts with a letter or a digit. |
| `description` | One line that says what it does, for `/extensions` and `/settings`. |
| `capabilities` | A list of what the extension may do. See [Functions and capabilities](#functions-and-capabilities). |
| `settings` | The options that `/settings` shows. |
| `version` | Such as `"1.2.0"`. See [Publish](#publish). |
| `confinable` | `true`: the option "Confine file tools" of the user limits `fs` to the working directory. Set it when the model chooses the paths. |

The extension `echo` in den also uses `hidden`. It has no effect in yours.

An extension of the same name replaces the one that den bundles. So choose a new name, unless you want that.

### Settings

Each name in `settings` is a key for `den.setting`. This is `greet/extension.json`:

```json
{
  "name": "greet",
  "description": "Greets people, and knows the date",
  "settings": {
    "greeting": {
      "type": "choice",
      "label": "Greeting",
      "choices": ["Hello", "Good day"],
      "default": "Hello",
      "description": "How /greet starts"
    },
    "loud": { "type": "bool", "label": "Loud", "default": false }
  }
}
```

| Type | Value | More fields |
|---|---|---|
| `bool` | `true` or `false` | |
| `text` | A text | |
| `number` | A whole number | `min`, `max` |
| `choice` | One of `choices` | `choices` |
| `model` | `"<provider>/<model>"`, or `"last"` for no choice | |
| `list` | The names that are off, as a list. The user sees a checklist. | `choices` or `from` |
| `numbers` | A table with a whole number for each name. The user sees one row for each name. | `choices` or `from`, `min`, `max` |
| `secret` | A key or a token. It is `""` when the user set none. | |

Every type except `secret` needs a `default`. den keeps a secret in `auth.json`, which only the user can read. A change of a setting loads the extensions again, so read settings once, at the top of `init.lua`.

For several names, use `list`. For a number for each name, use `numbers`. Use `text` only for one value, never for names with commas between them: the user would have to know and type each name.

This is `alarm/extension.json`, with both types:

```json
{
  "name": "alarm",
  "settings": {
    "off": { "type": "list", "label": "Sounds", "choices": ["bell", "horn"], "default": [] },
    "minutes": { "type": "numbers", "label": "Minutes", "from": "providers", "default": { "openai": 25 }, "min": 1 }
  }
}
```

This is `alarm/init.lua`:

```lua
local rings = { bell = true, horn = true }
for _, name in ipairs(den.setting("off")) do rings[name] = nil end
local minutes = den.setting("minutes")

den.command("alarm", function()
  local sound = rings.bell and "bell" or rings.horn and "horn" or "no sound"
  return sound .. " after " .. (minutes.openai or 0) .. " minutes"
end, { description = "Show when the alarm rings" })
```

The rows of both types come from one of these places:

- `choices`: the names that you know.
- `from`: names that den knows. `"extensions"` gives the other extensions, and `"providers"` gives the providers.
- `den.setting("off", { choices = names })` in `init.lua`: names that you find while the extension loads. `extension.json` still declares the option. The call also returns the value.

A saved name can be missing from the rows, such as that of a removed extension. Your code still gets it, so ignore a name that you do not know. In `numbers`, the user can also add a name. With `from = "providers"`, such a name is one model, as in `router/cx/gpt-6`, or ends with a `/` for a group of models, as in `router/cx/`. Let the most exact name win: the model, then the group, then the provider. All models of a provider have only its name, without a `/`.

Some options are known only when the extension runs, such as a key for each server in a file of the user. Declare such an option in `init.lua`, with the same fields: `den.setting("home", { type = "secret", label = "Key of home" })`. The call also returns the value. You can declare an option only while the extension loads, and once for each key.

## How den runs your code

These rules hold for every extension:

- den runs `init.lua` when it starts and at each `/reload`. There you register tools, commands and handlers. den calls them later.
- Each extension has its own Lua 5.4 state. Two extensions never share a variable.
- You have the libraries `string`, `table`, `math`, `utf8` and `coroutine`. There is no `io`, `os`, `debug`, `package`, `dofile` or `loadfile`. For files, processes and time, use `den`.
- Do not use `print`. It writes to stderr, over the screen of den.
- An extension has 64 MB of memory. It may run 200 million Lua instructions between two calls of a `den` function. Above a limit, den raises an error. Nothing catches the error of too many instructions: `pcall` returns, and den then stops the call at the next instruction. `xpcall` does not call its message handler for it.
- A failed call never stops den. The user sees an error, and all else goes on.

### Tasks

Each handler, tool and command runs as a task. While one waits for `den.sleep`, a process or the network, others run. So a variable can change while you wait.

⚠ Do not call a `den` function inside a callback of `gsub` or `table.sort`. Lua cannot wait there, so the call fails. Read the value before. Only `den.json` works there.

### Errors

`error("text", 0)` shows only your text. Without the `0`, Lua puts the file and the line before it. Use the `0` for a mistake of the model or the user.

### JSON

`den.json.encode(value)` makes JSON from a Lua value, and `den.json.decode(text)` does the opposite. Three rules matter:

- An empty table becomes `{}`. For an empty list, use `den.json.decode("[]")`.
- `den.json.null` stands for null in a list, and where you must send one. A null in a decoded object reads as nil.
- A decoded object keeps the order of its keys when you encode it again.

## Functions and capabilities

In `extension.json`, name each capability that you use. The user sees the list before an install. den refuses a call without its capability, and does not load an extension with a capability that it does not know.

| Capability | What it allows |
|---|---|
| `fs` | Read and write any file |
| `fs:cwd` | The same functions, but only in the working directory. A temp file works too. |
| `env` | Read environment variables, and those in `~/.den/.env` |
| `proc` | Run any command |
| `http` | Use the network |
| `http.serve` | Run a web server that only this computer can reach |
| `prompt` | Send prompts to the model |
| `secrets` | Read the keys and tokens of every extension. For your own, use `den.setting`. |
| `sessions` | List the sessions of all projects, and move them to a trash, restore and delete them |
| `session.open` | Open a new session with any model, and send prompts and commands there |
| `tools` | Call the tools of every extension, such as `bash`. See [Calls of other tools](#calls-of-other-tools). |

"While loading" says whether a function works at the top of `init.lua` or of a module. The others raise an error there. Call them in a handler, such as that of `session_start`.

| Function | Needs | While loading | What it does |
|---|---|---|---|
| `den.tool(spec)` | | yes | Registers a [tool](#tools) |
| `den.remove_tool(name)` | | yes | Takes away a tool of this extension |
| `den.tools()` | | no | The tools that you can [call](#calls-of-other-tools), sorted by name: `{name, description, parameters, deferred, finds_deferred}` |
| `den.deferred_tools(group)` | | no | The [deferred tools](#deferred-tools) of a group, or of all without one. Returns a second list with notes. |
| `den.command(name, run, opts)` | | yes | Registers a [command](#commands-and-keys) |
| `den.key(key, run, opts)` | | yes | Registers a [key](#commands-and-keys) |
| `den.on(event, handler, opts)` | | yes | Registers a handler of an [event](#events) |
| `den.provider(spec)` | | yes | Registers a [provider](#providers) |
| `den.setting(key)` | | yes | The value of a [setting](#settings). With a table as second argument, it declares the setting first. |
| `den.platform()` | | yes | `"linux"`, `"macos"` or `"windows"` |
| `den.executable()` | | yes | The path of the den that runs |
| `den.cwd()` | | yes | The working directory of the session |
| `den.now()` | | yes | Milliseconds since 1970 |
| `den.date()` | | yes | The local date, such as `"2026-12-30"` |
| `den.json.encode(value)` | | yes | Lua to JSON |
| `den.json.decode(text)` | | yes | JSON to Lua. Raises when the text is no JSON. |
| `den.sleep(ms)` | | no | Waits. Other tasks go on. |
| `den.task(run)` | | no | Runs a function on its own and returns at once |
| `den.cancelled()` | | no | Whether the user cancelled the running turn |
| `den.record(data)` | | no | Writes a table into the session file. See [Records](#records). |
| `den.name(text, opts)` | | no | Names the session, unless it has a name. Returns whether it did. `opts.session`: only while this session id is open. |
| `den.ui.status(id, text, opts)` | | no | Shows a [status item](#status-items) |
| `den.ui.widget(id, widget)` | | no | Shows a [widget](#widgets) |
| `den.ui.image(path, text)` | `fs` | no | Shows the user an [image](#images), and gives its full path |
| `den.ui.style(style)` | | no | Changes [colors](#style) |
| `den.ui.loaded(kind, names)` | | no | Tells the user [what you loaded](#what-you-loaded) |
| `den.ui.list_changed(name)` | | no | Tells den that the [list](#lists) of a command changed |
| `den.ui.insert(text, opts)` | | no | Puts text, or an image, into the [text field](#keys) where the user types |
| `den.ui.shows_forms(opts)` | | yes | Whether the client can show a [form](#forms), or with `{background = true}` one in the background |
| `den.ui.form(form, opts)` | | no | Asks the user with a [form](#forms) and waits for the answer, or goes on [in the background](#forms-in-the-background) |
| `den.prompt(text, opts)` | `prompt` | no | Sends a prompt. See below. |
| `den.session.open(spec)` | `session.open` | no | Opens a [new session](#open-a-session) and gives its id |
| `den.session.history()` | | no | The [conversation](#messages-and-content-blocks) of the open session, as the model has it now |
| `den.session.read(path)` | `fs` | yes | The text of a [session file](#session-files), without the data of its images |
| `den.sessions.groups()` | `sessions` | no | The [groups of sessions](#old-sessions) of all projects |
| `den.sessions.trash(ids, unused_since)` | `sessions` | no | Moves groups to the trash |
| `den.sessions.trashed()` | `sessions` | no | The groups in the trash |
| `den.sessions.restore(id)` | `sessions` | no | Puts a group of the trash back |
| `den.sessions.delete(ids, unused_since)` | `sessions` | no | ⚠ Deletes groups of the trash for good |
| `den.env(name)` | `env` | yes | A variable or nil. Without a name: a table of all. |
| `den.secrets()` | `secrets` | yes | The secrets of every extension, by `"<extension>.<key>"` |
| `den.fs.read(path, opts)` | `fs` | yes | The text of a [file](#files), or of its start |
| `den.fs.write(path, content)` | `fs` | yes | Creates or replaces a file, with its directories |
| `den.fs.list(path)` | `fs` | yes | The entries of a directory: `{name, type}`, `type` is `"dir"` or `"file"` |
| `den.fs.image(path)` | `fs` | yes | Stores an image for the model, or gives nil. See [Tools](#tools). |
| `den.fs.temp(name, content)` | `fs` | yes | Writes a temp file that only the user can read, and gives its path |
| `den.proc.spawn(spec)` | `proc` | yes | Starts a [process](#processes) |
| `den.proc.which(cmd)` | `proc` | yes | The full path of a program, or nil |
| `den.http(request)` | `http` | yes | Sends a [request](#http) and gives the whole answer |
| `den.http.open(request)` | `http` | yes | Sends a request and gives a stream |
| `den.http.serve(spec)` | `http.serve` | yes | Starts a [web server](#http) |

**`den.prompt`** starts a turn, or joins the running one. It returns at once. The options say what the user sees in place of a long text:

- `label`: a short text for it. When your text starts with exactly this label, the open block does not show it twice.
- `note`: a title for an addition, such as `"skill grilling"`. `request` is then the part that the user typed.

With `starts_turn = false`, the prompt starts no turn. It joins the running one, or waits for the next prompt of the user. Use it for news that the model needs later. The option `record` is for [records](#records).

With the option `session`, den sends the prompt only while the session with this id is open. Give it for work that takes time, such as a process in the background: the user can start another session meanwhile.

**`den.task`** goes on after a tool or a turn ended, until `/reload` or the exit of den.

### Records

`den.record(data)` keeps a table with named fields in the session file. The model and the screen never get it. ⚠ Never write a secret into a record. Write one only when something changed.

You get all your records back in `session_start` and `branch`. So your state survives a restart, `/reload`, `/resume`, `/fork` and `/tree`.

A crash can come between a prompt and its record. To write both at once, put the record into the prompt: `den.prompt(text, { record = { sent = 3 } })`. A tool does the same with `record` in its result. You get these records back with the others.

A prompt can wait for the running turn, and a `/reload` or another session can come first. Then den drops a prompt that has a record. So look for the record in `session_start` and `branch`, and send the prompt again when it is missing.

## Tools

`den.tool` takes `name`, `description`, `parameters` (a JSON Schema) and `run`. The model reads the description, so say what the tool does and when to use it. Tool names are unique over all extensions.

den does not check the input against the schema. Check what you need.

`run(input, call)` returns the result for the model:

- a text, or
- `{content = text, is_error = true, images = {image}, record = {}}`. Only `content` is required. The model does not get the [record](#records).

An error in `run` becomes a result with `is_error`, so the model can try again.

`call` has these fields:

- `call.output(text)` shows output while the tool runs. The model does not get it. [Processes](#processes) has an example.
- `call.id` is the id of the tool call.
- `call.parent` is the id of the tool call that made this one. It is nil when the model made it.
- `call.run(name, input)` and `call.run_all(calls)` call [other tools](#calls-of-other-tools).

To give the model an image, put what `den.fs.image(path)` returned into `images`. The function takes PNG, JPEG, GIF and WebP. It returns nil when the file is missing or no image. It raises an error when the image is larger than 50 MB, has more than 50 million pixels, or den cannot decode it.

When a tool result names the image, den writes it into the session file, where it stays. Before that, den keeps it only until `/reload` or the exit, so do not save such a value for later.

When the user cancels the turn, den kills the processes and requests of the turn. A tool that waits with `den.sleep` must ask `den.cancelled()` itself.

### How the calls show

The user sees the calls of a tool in the transcript. Four optional fields of `den.tool` say how they look. The model gets none of them.

| Field | What it does | Example |
|---|---|---|
| `words` | Names the calls where den counts them. It needs `verb`, `one` and `many`. | `{verb = "searched the web", one = "time", many = "times"}` gives `Searched the web 2 times` |
| `subject` | Says what a call shows after the name of the tool. It is a template, or a list of them. | `"{query}"` gives `web_search capital of Peru` |
| `top_level` | Makes the tool a top-level tool: its calls always show, and no count has them. | `true` |
| `open` | Lets the result of a top-level call start open | `true` |

In a template, `{name}` stands for the first line of that argument. A tool with several uses needs several templates, such as `{"{query} on {site}", "{query}"}`. The first one whose arguments are all there wins. An empty text counts as missing.

Use `top_level` only when each call matters to the user, such as a question to them. Most tools do not need it: a closed group of calls hides them until a click. The user has the last word, with `Top-level tools` in `/settings`.

- Without `words`, the user reads `Called 2 tools`.
- Without a `subject`, or when no template fits, den shows the `path` or the `pattern`, then the first text argument. It shows JSON only when there is none.
- den does not store the fields in the session file. An old session shows the calls with the fields of today.
- An older den ignores these fields, so you need no second version.

### Calls of other tools

A tool can call other tools while it runs, also those of other extensions. This needs the capability `tools`.

| Function | What it does |
|---|---|
| `call.run(name, input)` | Calls one tool and returns its result: `{content, is_error, images}` |
| `call.run_all(calls)` | Makes several calls at the same time. `calls` is a list of `{name, input}`. Returns their results in the same order. |

This extension has a tool that compares two files. It is `compare/extension.json`:

```json
{ "name": "compare", "description": "Tool: compares two files", "capabilities": ["tools"] }
```

And `compare/init.lua`:

```lua
den.tool({
  name = "compare",
  description = "Tell whether two files have the same text",
  words = { verb = "compared", one = "pair of files", many = "pairs of files" },
  subject = "{a} and {b}",
  parameters = {
    type = "object",
    properties = { a = { type = "string" }, b = { type = "string" } },
    required = { "a", "b" },
  },
  run = function(input, call)
    local results = call.run_all({
      { name = "read", input = { path = input.a } },
      { name = "read", input = { path = input.b } },
    })
    for _, result in ipairs(results) do
      if result.is_error then return result end
    end
    return results[1].content == results[2].content and "the same" or "not the same"
  end,
})
```

`compare/test/compare_test.lua` brings a `read` of its own, because a test has no other tools:

```lua
local test = require("den.test")

local files = { a = "1", b = "1", c = "2" }
local function read(input) return files[input.path] or error("no file " .. input.path, 0) end

test("compares two files", function()
  den.tool({ name = "read", run = read })
  test.equal(test.tool("compare", { a = "a", b = "b" }).content, "the same")
  test.equal(test.tool("compare", { a = "a", b = "c" }).content, "not the same")
  test.equal(test.tool("compare", { a = "a", b = "d" }), { content = "no file d", is_error = true })
end)
```

These rules hold for such calls:

- The model gets only what your tool returns. The user sees each call in the transcript, under the call of your tool.
- `tool_call` and `tool_result` handlers run as for a call of the model. So they can block the call or change its result.
- A tool that fails, is blocked or is not there gives a result with `is_error`. The flag `--tools` takes tools away here too.
- After a cancel of the turn, both functions raise the error `cancelled`. Let it end your tool.
- They work only while your tool runs. den waits for the calls that a `den.task` of yours still makes when your tool returns.
- `den.tools()` lists the tools that you can call now. The list can grow: a server of `mcp` adds its tools when it answers.
- den does not limit how many calls run at the same time. Do it yourself when the model chooses them.

### Deferred tools

Each tool takes room in every request. An extension with many tools can defer them: `den.tool({name = "docs_search", deferred = "docs", …})`. `deferred` names the group of the tool, such as the server it comes from.

The request leaves out a deferred tool while the model has a tool with `finds_deferred = true`. That one looks for deferred tools and calls them with `call.run`. The extension `codemode` of den-extensions has such a tool. Without one, the model gets a deferred tool as any other, also when `--tools` leaves out the one that finds it.

- Tell the model in the system prompt which groups there are, because it does not see the tools. Use a text that stays the same while tools come and go, or the prompt cache is lost.
- `den.deferred_tools(group)` gives the deferred tools to a tool that looks for them. Before that, den runs the handlers of the event `deferred_tools`.
- Such a handler can wait, register more tools, and return a text that says why some are missing. Ask `den.cancelled()` while you wait.

## Commands and keys

The user runs a command as `/name`, with what it accepts after that. This is `greet/init.lua`:

```lua
local greeting, loud = den.setting("greeting"), den.setting("loud")

den.command("greet", function(name)
  local text = greeting .. ", " .. name .. "!"
  return loud and text:upper() or text
end, {
  description = "Greet somebody",
  argument = { name = "name", description = "Who to greet", required = true },
})
```

The function gets the argument as a text, or `""` when the user gave none. The user sees the text that it returns, or a [list](#lists). The model does not get this text. To send something to the model, use `den.prompt`.

### Arguments

⚠ A command that declares nothing takes no argument. So declare what stands after the name of a command. den then does this for you, and your function needs no parser:

- It shows the argument in the popup and completes it.
- It refuses anything else, with an error that lists what the command accepts.

`argument` has these fields:

| Field | Meaning |
|---|---|
| `name` | One word for it. The user sees `<name>`, or `[name]` when it is not required. |
| `description` | One line for the popup |
| `required` | `true`: den refuses the command without it. Default: `false`. |
| `choices` | The only values that it can have: a list, or a function that returns one. Each is a text or `{value, description}`. Without choices, it is free text: all that follows, spaces and lines too. |

For a command that does several things, give `subcommands` in place of `argument`. Each has a `name`, a `description`, a function `run` and, when it needs one, an `argument`. Add this to `greet/init.lua`:

```lua
local friends = { "Ada", "Grace" }

local function remove(name)
  for i, friend in ipairs(friends) do
    if friend == name then table.remove(friends, i) end
  end
end

den.command("friends", function() return table.concat(friends, ", ") end, {
  description = "Show or change your friends",
  subcommands = {
    { name = "add", description = "Add a friend", run = function(name) friends[#friends + 1] = name end,
      argument = { name = "name", description = "The new friend", required = true } },
    { name = "remove", description = "Remove a friend", run = remove,
      argument = { name = "friend", description = "Who goes", required = true, choices = function() return friends end } },
    { name = "remove all", description = "Remove all friends", run = function() friends = {} end },
  },
})
```

These rules hold for declared arguments:

- The function of the command itself runs for `/friends` alone.
- The name of a subcommand can have several words. The longest match wins: `/friends remove all` removes everybody.
- den calls a function of `choices` while the user types, also during a turn, and again before the command runs. So keep it fast. When it fails, the user sees the error and no choices.
- A wrong declaration, such as a field that den does not know, is an error when the extension loads.

### Lists

A command, or a subcommand, can return a list in place of a text. den shows it as a menu: typing filters the rows, and a key runs an action on the marked one. `den -p` prints the rows as text. This is `timers/extension.json`:

```json
{ "name": "timers", "description": "Command: /timers shows your timers and stops them" }
```

And `timers/init.lua`:

```lua
local timers = {}

local function list()
  local rows = {}
  for id, timer in ipairs(timers) do
    rows[id] = timer.ended and { id = id, mark = "✓", color = "good", label = timer.label, group = "Over" }
      or { id = id, mark = "◆", color = "info", label = timer.label, since = timer.started, group = "Running" }
  end
  return {
    title = "timers",
    empty = "no timers; /timers start <text> makes one",
    rows = rows,
    actions = {
      { key = "enter", label = "shows it", run = function(id)
        local timer = timers[tonumber(id)]
        return "# " .. timer.label .. "\n\n" .. ((timer.ended or den.now()) - timer.started) // 1000 .. " s"
      end },
      { key = "ctrl+x", label = "stops it", run = function(id)
        local timer = timers[tonumber(id)]
        if timer.ended then error(timer.label .. " is over", 0) end
        timer.ended = den.now()
      end },
    },
  }
end

den.command("timers", list, { description = "Your timers", subcommands = {
  { name = "start", description = "Start a timer", argument = { name = "label", description = "What for", required = true },
    run = function(label)
      local timer = { label = label, started = den.now() }
      timers[#timers + 1] = timer
      den.task(function()
        den.sleep(60000)
        timer.ended = timer.ended or den.now()
        den.ui.list_changed("timers")
      end)
    end },
} })
```

`timers/test/timers_test.lua`:

```lua
local test = require("den.test")

test("stops a timer", function()
  test.command("timers", "start tea")
  test.equal(test.command("timers").rows[1].group, "Running")
  local text, list = test.action("timers", "ctrl+x", 1)
  test.equal(text, nil)
  test.equal(list.rows[1].group, "Over")
  test.fails(function() test.action("timers", "ctrl+x", 1) end, "tea is over")
  test.contains(test.action("timers", "enter", 1), "# tea")
end)
```

| Field of the list | Meaning |
|---|---|
| `title` | Required. The start of the top line, which also names the keys. |
| `rows` | Each has the fields of a [widget row](#widgets), a required `id` of its own, and an optional `group`. The name of the group is a heading over its rows. Rows without a group come first. |
| `actions` | Each has a `key`, a `label`, a function `run(id)` and an optional `confirm` |
| `empty` | What shows when there are no rows |

These rules hold for actions, and for rows that change:

- `key` is `"enter"` or `"ctrl+"` with one of the letters b, d, f, g, l, n, r, x and y. den or the terminal uses the others. A letter alone always filters.
- Use `ctrl+d` to delete the marked row and `ctrl+x` to stop it, as den and its extensions do.
- Set `confirm = true` on an action that deletes something. den then asks for a second press of the key, and any other key cancels. `test.action` runs the action at once.
- `run` gets the id of the marked row as a text, also when you gave a number. It works during a turn too.
- When `run` returns a text, den shows it as a page in place of the conversation. A text with Markdown blocks shows as Markdown. Put the output of a program into a code block. Return nothing for an action that only changes something.
- An error in `run` shows at the list.
- After each action den runs the command again with the same argument, and shows the new rows. The mark stays on its id. So keep the command fast, and let it change nothing.
- When something else changes the rows, such as the end of a job, call `den.ui.list_changed("timers")`. den then runs the command again if the user has its list open. For a time that runs, use `since`: it needs no call.

### Open a session

`den.session.open(spec)` opens a new session in place of the one that is open, as `/new` does. It returns the id of the new session. All fields of `spec` are optional:

| Field | Meaning |
|---|---|
| `model` | `"<provider>/<model>"`. Without it, the session keeps the model of now. |
| `level` | The thinking level, such as `"high"`. Without it, the session keeps the level of now. |
| `parent` | The id of the session under which `/resume` shows the new one |
| `record` | A table that `session_start` of the new session gets in `records`, as from `den.record`. Only your extension gets it. |
| `prompt` | The first prompt, as if the user typed it. `"/skill:tdd fix it"` runs that command of an extension. Commands of den, such as `/compact`, do not work here. |
| `message` | A text of yours for the model, which follows the prompt. The user sees it as a closed block. Without a `prompt`, it starts the turn alone. |
| `label` | The title of that block. Default: the name of your extension. |

These rules hold for a new session:

- The function works only in a command that the user runs, and once for each run. During a turn, and in a key, a tool or an action of a list, it raises an error. A command that the user types during a turn waits for the end of the turn, so it works.
- den checks everything before it leaves the old session. After an error, such as for an unknown model, the old session is still open and nothing was sent. den cannot check the model of a provider that has no list of models.
- `session_start` runs before the function returns. So `den.record` and `den.name` after it work on the new session.
- den sends the prompt when your command ended. When the command fails, den sends nothing.

This extension reviews the work of a session in a new one, and keeps the task. It is `review/extension.json`:

```json
{ "name": "review", "description": "Command: reviews your work in a new session", "capabilities": ["session.open"] }
```

`review/init.lua`:

```lua
local session, task

den.on("session_start", function(event)
  session = event.session_id
  local last = event.records[#event.records]
  task = last and last.task
end)

den.command("task", function(text)
  task = text
  den.record({ task = text })
end, { description = "Say what you work on", argument = { name = "text", description = "The task", required = true } })

den.command("review", function(text)
  if not task then error("first use /task to say what you work on", 0) end
  den.session.open({
    level = "high",
    parent = session,
    record = { task = task },
    prompt = text ~= "" and text or nil,
    message = "Review the changes on this branch. The task was: " .. task,
    label = "review",
  })
end, { description = "Review the work in a new session", argument = { name = "text", description = "What to look at" } })
```

`review/test/review_test.lua`:

```lua
local test = require("den.test")

test("reviews in a new session, which knows the task", function()
  test.fails(function() test.command("review") end, "first use /task")
  test.command("task", "fix the footer")
  test.replies({ { text = "Looks good." } })
  test.command("review", "Look at the tests") -- waits for the end of the turn
  local prompts = test.messages("prompt")
  test.equal(prompts[1].text, "Look at the tests")
  test.equal(prompts[2].text, "Review the changes on this branch. The task was: fix the footer")
  test.equal(test.messages("session")[1].level, "high")
end)
```

### Old sessions

`den.sessions` lists the sessions of all projects and moves old ones to a trash. ⚠ It works on the conversations of the user, so ask before you move or delete.

A group is an original with its forks, its subagents and the sessions that were opened under it. It always moves as a whole:

| Field of a group | What it is |
|---|---|
| `id` | The id of the group. In the trash, it has another one. |
| `used` | When one of its sessions changed last, in milliseconds as from `den.now()` |
| `open` | Whether a den has one of its sessions open. Not in the trash. |
| `trashed` | When it came to the trash. Only there. |
| `sessions` | A list of `{id, label, cwd, used, parent, kind}`, the original first. `label` is the name or the first prompt, and can be nil. `kind` is `"fork"`, `"subagent"` or nil. |

These rules hold:

- `trash` and `delete` take a list of ids and the time `unused_since`. A group that is open, or that someone used since that time, stays. Both return `{done, kept}`: the ids that moved, and a table with the reason for each other id.
- `delete` takes only groups of the trash. One that came there since `unused_since` stays.
- `restore` never overwrites a file. When a place is taken, it raises an error and moves nothing. A restored group counts as used now.
- Only one den at a time can call these functions. In another one they raise an error.
- After a crash in the middle, the next call puts the sessions back.
- The trash is `~/.den/trash`, so `/resume` and `--continue` do not find what is in it. Sessions from `--session-dir` never move.

### Command names inside a prompt

A command runs only when it starts the input. With `inline = true`, den also completes its name inside a text. den does not run the command there: the prompt goes to the model with the name in it.

Handle the name in a `prompt` handler. Add this to `greet/init.lua`:

```lua
den.command("today", function() return den.date() end, { description = "The date", inline = true })

-- "What happened on /today?"
den.on("prompt", function(event)
  local text, count = event.text:gsub("/today", den.date())
  if count > 0 then return { text = text, note = "date of today" } end
end)
```

### Keys

A key is `ctrl+`, `alt+` or `ctrl+alt+` with a small letter or a digit. It works during a turn too. Add this to `greet/init.lua`:

```lua
den.key("alt+d", function() den.ui.insert(den.date()) end, {
  action = "greet.date",
  description = "Put the date into the prompt",
})
```

`den.ui.insert` puts the text at the cursor: into the input, or into the text field of a [form](#forms) while the user types an answer or a note. In other parts of a form, den ignores the key.

To insert an image, give a text that stands for it, and its path: `den.ui.insert("[Image #1] ", { image = path })`. Give each image a different text. The user deletes the text to remove the image.

- In a form, den puts the image into the answer.
- In the input, den inserts only the text. Your [`prompt` handler](#events) tells the model about the image.

The user can choose another key in `/keys`. `action` is the name of the action in `keybindings.json`. A key that den itself uses never reaches the extension.

## Events

`den.on(event, handler)` runs the handler at each event. Handlers run one after another, in the order in which den loaded the extensions. When one fails, the user sees an error and the others still run.

| Event | When | Data |
|---|---|---|
| `session_start` | A session opens: at the start, and after `/new`, `/resume`, `/fork` and `/reload` | `session_id`, `cwd`, `data_dir`, `interactive`, `terminal`, `tools`, `resumed`, `provider`, `model`, `level`, `history`, `records`, and `reloaded` after `/reload` |
| `prompt` | Before a prompt enters the conversation | `text` |
| `before_turn` | At the start of a turn, after `prompt` | `prompt`, `name`, `first_prompt`, `sent` |
| `before_reply` | Before each call of the model in a turn, the first one too | `used`, `limit`, `compact_at`, `sent` |
| `steer` | A prompt joined the running turn. `before_turn` does not run for it. | `prompt` |
| `tool_call` | Before a tool runs | `id`, `name`, `input`, `parent` |
| `tool_output` | A tool of another extension called `call.output` | `id`, `text` |
| `tool_result` | After a tool ran, or was blocked | `id`, `name`, `parent`, `content`, `is_error`, `images` |
| `deferred_tools` | A tool asks for the [deferred tools](#deferred-tools) | `group` |
| `before_compact` | Before a compaction | `used`, `limit`, `manual`, `messages` |
| `compact` | A summary is ready, which will replace old messages | `summary`, `messages`, `from`, `to` |
| `branch` | The user went to another point with `/tree` | `session_id`, `history`, `records` |
| `stop` | A turn ended. The next prompt does not wait for the handler. | `text`, `error` |
| `shutdown` | den ends or loads the extensions again. It waits at most 3 seconds. | `reason` |
| `model` | The provider, the model or the level changed | `provider`, `model`, `level`, `context_window` |
| `meter` | The use of the context can have changed, also right after `session_start` | `used`, `limit` |

Some handlers can return an answer:

| Event | Answer | What it does |
|---|---|---|
| `prompt` | A text, or `{text, note, received}` | Replaces the prompt for the model. The user still sees what was sent, with the `note`. `received = true` shows it as a message that the extension received. |
| `before_turn` | A text | Joins the system prompt. Only for text that stays the same in a session. |
| `before_turn` | `{parts = {{title = "title", text = "text"}, …}}` | Each text joins the system prompt, with a blank line between them. `/context` shows each alone, under its title. |
| `before_turn` | `{message = "text"}` | The model gets the text after this prompt, and still has it in later turns. The user sees it only in `/context`. |
| `before_reply` | `{message = "text", label = "title"}` | The model gets the text at this point of the turn, and still has it later. The user sees it in the transcript as a closed block with the `label`, or the name of the extension. |
| `tool_call` | `{block = "reason"}` | Stops the call. The model gets the reason. The first block counts. |
| `tool_output` | A text | Replaces the output on the screen. `""` shows nothing. |
| `tool_result` | `{content, is_error, images}` | Replaces the result. Without `images`, those of the tool stay. |
| `deferred_tools` | A text | A note for the tool that asks, such as why tools are missing |
| `before_compact` | `{summary, keep}` | Compacts your way; each field is optional. See [Compaction](#compaction). The first answer counts. |
| `before_compact` | `false` | Waits until the next reply |
| `compact` | A text | Replaces the summary |

For `prompt`, `tool_output` and `tool_result`, the next handler gets the changed value. Return nil to change nothing.

What the fields mean:

- `interactive` is true when someone drives the session, and den goes on after a turn. Background work needs it. It is false in `den -p`.
- `terminal` is true when den owns the terminal, as with its screen. It is false in `den -p`, and in `den acp`, where `interactive` is true. Before you claim the terminal, such as its title or its pane, check this field. An older den does not send it, so `event.interactive and event.terminal ~= false` works with each den.
- `tools` lists the names of the flag `--tools`, and is nil without it.
- `resumed` is true when the session has a past. `history` is that past, and is empty for a new session.
- `data_dir` is where den keeps its files. Put your own files there, not in the working directory.
- `provider` and `model` can be nil: when the user chose none yet, or chose the default of the provider.
- `first_prompt` is the first prompt that the user typed in the session. `name` is the session name. Both can be nil.
- `sent` lists the messages that your `before_turn` and `before_reply` handlers gave and that the model still has, the oldest first. A compaction takes messages away, and `/tree` can go to a point before them.
- `images` is there only when the result has some.
- `parent` is there only when [another tool made the call](#calls-of-other-tools). It is the id of the call of that tool. Several such calls can run at the same time, so keep what you remember of a call by its `id`.
- `used` is the number of tokens in the context, `limit` its size, and `compact_at` the number at which den compacts. `limit` and `compact_at` are 0 when den does not know the size.
- `manual` is true when the user typed `/compact`.
- `from` and `to` are the ids of the first and last entry in the session file that the summary replaces.
- `error` is there only after a failed turn. Then `text` is nil.
- `reason` is `"quit"`, `"signal"` or `"reload"`.
- `context_window` is there only when den knows it.

`den.on("before_turn", handler, { preview = true })` says that the handler only returns a text and changes nothing. Then `/context` can show the text before the first turn.

`den.on("tool_call", handler, { block_on_error = true })` stops the call when the handler fails, and the model gets the error as the reason. Use it for a check that must not be skipped. `pcall` is not enough for that: it cannot catch the error of a handler that runs too long. Without the option, the tool runs after an error.

⚠ Do not put text that changes, such as a time, into the system prompt. A provider keeps the start of a request in a cache. When the system prompt changes, the user pays for the whole conversation again.

Return `{message = text}` for such text, and only when it is new. This extension tells the model the git branch. It is `branch/extension.json`:

```json
{ "name": "branch", "description": "Tells the model the git branch", "capabilities": ["fs:cwd"] }
```

`branch/init.lua`:

```lua
den.on("before_turn", function(event)
  local found, head = pcall(den.fs.read, ".git/HEAD")
  local branch = found and head:match("^ref: refs/heads/(%S+)")
  if not branch then return end
  local text = "The git branch is now " .. branch .. "."
  if event.sent[#event.sent] ~= text then return { message = text } end
end, { preview = true })
```

`branch/test/branch_test.lua`:

```lua
local test = require("den.test")

test("tells the branch once", { files = { [".git/HEAD"] = "ref: refs/heads/main\n" } }, function()
  local text = "The git branch is now main."
  test.equal(test.event("before_turn", { prompt = "hi", sent = {} }), { messages = { text } })
  test.equal(test.event("before_turn", { prompt = "hi", sent = { text } }), { messages = {} })
end)
```

⚠ A `tool_call` handler that blocks a call stops mistakes. It is no protection against a model that looks for a way around it.

This extension blocks a `git push` of the model, and counts how often. It is `guard/extension.json`:

```json
{ "name": "guard", "description": "Leaves git push to the user" }
```

And `guard/init.lua`:

```lua
local blocked = 0

local function restore(event)
  local last = event.records[#event.records]
  blocked = last and last.blocked or 0
end
den.on("session_start", restore)
den.on("branch", restore)

den.on("before_turn", function() return "Never push to a git remote." end, { preview = true })

den.on("tool_call", function(event)
  if event.name ~= "bash" or not tostring(event.input.command):find("git push", 1, true) then return end
  blocked = blocked + 1
  den.record({ blocked = blocked })
  return { block = "only the user may push" }
end)

den.command("guard", function() return blocked .. " blocked" end)
```

### Compaction

den compacts before a call of the model when the context reaches the option `compact_at`, and when the user types `/compact`. The model writes a summary of all that came before the last prompt. A `before_compact` handler can change that:

- `summary` is your text in place of the summary of the model. den then asks no model.
- `keep` is the number of the first message in `messages` that stays as it is. den replaces those before it. It can be inside a turn, but not a message with the role `tool`. `#messages + 1` keeps none.
- `false` waits until the next reply. den ignores it for `/compact`, and when 95 % of the context is full.

When the handler fails or returns nil, den compacts as it always does. `compact` handlers get every summary, also yours.

This extension writes the summary without a model. It is `prompts/extension.json`:

```json
{ "name": "prompts", "description": "Compaction: keeps only the prompts of the user" }
```

`prompts/init.lua`:

```lua
den.on("before_compact", function(event)
  local prompts = {}
  for _, message in ipairs(event.messages) do
    if message.role == "user" then prompts[#prompts + 1] = "- " .. message.content[1].text end
  end
  return { summary = "The user asked:\n" .. table.concat(prompts, "\n"), keep = #event.messages + 1 }
end)
```

`prompts/test/prompts_test.lua`:

```lua
local test = require("den.test")

test("keeps the prompts", function()
  local messages = { { role = "user", content = { { type = "text", text = "Fix it" } } } }
  test.equal(test.event("before_compact", { messages = messages }), { summary = "The user asked:\n- Fix it", keep = 2 })
end)
```

## Messages and content blocks

The conversation has the same form for every provider. You get it from `den.session.history()`, in `history`, in `messages` of `before_compact` and `compact`, and in the request of a provider. It is a list of `{role, content}`, and `content` is a list of blocks.

| Role | Blocks |
|---|---|
| `user` | `{type = "text", text, extension}`. `extension` is there only when an extension added the block with `{message = text}`; its value is the name. |
| `assistant` | `{type = "text", text}` and `{type = "tool_call", id, name, input}` |
| `tool` | `{type = "tool_result", id, content, is_error, images}`. `id` is that of the call. |

These rules hold for the blocks and messages:

- `images` is there only when there are any: `{id, media_type, bytes}`. `bytes` is the size, not the image. See [HTTP](#http) to send one.
- All results of one reply are in one `tool` message.
- An `assistant` message can have no block, when the model said nothing.
- A summary is a `user` message.
- Thinking is not in the conversation.

This extension shows the conversation as JSON, and has a tool to try it with. It is `history/extension.json`:

```json
{ "name": "history", "description": "Tool: a weather report, and /history shows the conversation" }
```

`history/init.lua`:

```lua
den.command("history", function() return den.json.encode(den.session.history()) end)

den.tool({
  name = "weather",
  description = "The weather in a city",
  parameters = { type = "object", properties = { city = { type = "string" } }, required = { "city" } },
  run = function(input) return "Snow in " .. input.city end,
})
```

`history/test/history_test.lua`:

```lua
local test = require("den.test")

test("a turn with a tool", function()
  test.replies({
    { text = "I look.", tool_calls = { { id = "1", name = "weather", input = { city = "Oslo" } } } },
    { text = "It snows." },
  })
  test.prompt("How is Oslo?")
  local history = assert(test.command("history"))
  test.equal(den.json.decode(history), {
    { role = "user", content = { { type = "text", text = "How is Oslo?" } } },
    { role = "assistant", content = {
      { type = "text", text = "I look." },
      { type = "tool_call", id = "1", name = "weather", input = { city = "Oslo" } },
    } },
    { role = "tool", content = {
      { type = "tool_result", id = "1", content = "Snow in Oslo", is_error = false },
    } },
    { role = "assistant", content = { { type = "text", text = "It snows." } } },
  })
end)
```

## Providers

A provider sends the conversation to a model and gives the answer to den, piece by piece. For an endpoint with the API of OpenAI or Anthropic you need no extension: add it to [`~/.den/providers.json`](models.md#an-api-key-or-a-local-model), and its key in `/settings`.

`stream(request, emit)` runs for each call of the model and returns when the answer is complete. Raise an error when the call fails.

| Field of `request` | Meaning |
|---|---|
| `system` | The system prompt |
| `messages` | The [conversation](#messages-and-content-blocks) |
| `tools` | A list of `{name, description, parameters}` |
| `purpose` | `"turn"`, or `"compact"` for a summary. The last message then asks for the summary, and `tools` is empty. |
| `model` | The id of the model that the user chose. Nil: use your default. |
| `level` | The thinking level: `"off"`, `"minimal"`, `"low"`, `"medium"`, `"high"` or `"xhigh"`. den always sends one, `"medium"` unless the user chose another. Map it to what your API takes, and ignore it for a model that cannot reason. |

`emit(event)` gives den one piece of the answer:

| Event | Fields |
|---|---|
| `{type = "text"}` | `text`: the next piece |
| `{type = "thinking"}` | `text`: the next piece |
| `{type = "tool_call"}` | `id`, `name`, `input`: a complete call. den runs it after `stream` returned. |
| `{type = "usage"}` | `input`, `output`, `cache_read`, `cache_write`: the tokens. Their sum is the size of the context, so `input` leaves out what the cache served. Optional: `context_window`, and `model` for the model that answered. |
| `{type = "stop"}` | `reason`: such as `"end_turn"`, `"tool_use"` or `"max_tokens"`. den writes it into the session file. |

The other fields of `den.provider`:

- `context_window`: the size of the context, until den knows that of the model.
- `models()`: returns a list of `{id, name, context_window}` for `/model`. Only `id` is required. Without this function, `/model` shows the provider once, with its default.

This provider repeats the last message. It is `parrot/extension.json`:

```json
{ "name": "parrot", "description": "Provider: repeats the last message" }
```

And `parrot/init.lua`:

```lua
den.provider({
  name = "parrot",
  context_window = 8000,
  models = function()
    return { { id = "small", context_window = 8000 }, { id = "large", name = "Large parrot", context_window = 32000 } }
  end,
  stream = function(request, emit)
    if request.purpose == "compact" then
      emit({ type = "text", text = "The user talked to a parrot." })
      return
    end
    if request.level ~= "off" then emit({ type = "thinking", text = "Level " .. request.level }) end
    local last = request.messages[#request.messages]
    for _, block in ipairs(last.content) do
      if block.type == "text" then emit({ type = "text", text = block.text }) end
    end
    emit({ type = "usage", input = 100, output = 10, model = request.model or "small" })
    emit({ type = "stop", reason = "end_turn" })
  end,
})
```

Try it with `den --extension ./parrot --provider parrot`.

## Status items, widgets, images and style

Your extension can show short texts, rows and images, and change colors. An extension cannot draw on the screen in another way.

A color is a name or a fixed color such as `"#ff9f43"`. The names are `accent`, `good`, `warning`, `bad`, `info` and `dim`. A name follows the theme of the user, so prefer it.

### Status items

`den.ui.status(id, text, opts)` shows a short text at the bottom of the sidebar, or in the line under the input of a narrow screen. The user can order and hide it with `/widgets`. It takes:

- `id`: a call with the same `id` replaces the item. All extensions share the ids, so put your name into yours.
- `text`: nil removes the item.
- `opts.color`: the color of the item. Use `bad` only for a problem. On a narrow screen such an item goes before the others.
- `opts.position`: `"left"` (the default) or `"right"`. Until the user orders the items, those with `"left"` come before those with `"right"`.

### Widgets

`den.ui.widget(id, widget)` shows a titled block of rows. den places it, and the user can order and hide it with `/widgets`. A nil widget removes it. [Processes](#processes) has an example.

A widget without rows does not show, but `/widgets` lists it. So register yours in `session_start`.

| Field of the widget | Meaning |
|---|---|
| `title` | Required |
| `count` | Stands beside the title |
| `summary` | The short text for a narrow screen. Default: the title and the count. |
| `color` | Of `count` and `summary` |
| `replaces` | The id of a status item with the same data. It hides while the widget shows. |
| `rows` | At most 50 |

| Field of a row | Meaning |
|---|---|
| `mark` | One sign before the label |
| `label` | The text |
| `cut` | `"start"` keeps the end of a long label, such as a path |
| `values` | A list for the right end: texts, or `{text, color}` |
| `color` | Of the mark and the bar |
| `bar` | A bar, from 0 to 1 |
| `since` | A time of `den.now()`. The row shows the time that passed. |

### Images

`den.ui.image(path, text)` shows the user a PNG, JPEG, GIF or WebP file. The image stands in the conversation at the place of the call and scrolls with it. Of a GIF, the user sees the first frame. The model gets nothing of it, so a tool must say in its result what it showed. To give an image to the model, see [Tools](#tools).

This extension adds the command `/peek <file>`. It is `peek/extension.json`:

```json
{ "name": "peek", "description": "/peek shows an image", "capabilities": ["fs"] }
```

`peek/init.lua`:

```lua
den.command("peek", function(file)
  den.ui.image(file)
end, { description = "Show an image", argument = { name = "file", description = "The path", required = true } })
```

`peek/test/peek_test.lua`:

```lua
local test = require("den.test")

test("says why a file cannot show", { files = { ["notes.txt"] = "hi" } }, function()
  test.fails(function() test.command("peek", "notes.txt") end, "it is no PNG, JPEG, GIF or WebP image")
  test.equal(#test.messages("shown_image"), 0)
end)
```

- den draws the image in Ghostty and in kitty 0.28 or later, also inside tmux with `allow-passthrough on`. In another terminal, the user sees the path as a link that opens the file. An editor (`den acp`) shows the text and the path as a part of the reply. `den -p` prints both on stderr.
- `text` is optional and has one line. It says what the image shows, and it stands beside the path.
- den raises an error when the file is missing, is larger than 50 MB, or is no image that it can read.
- ⚠ The session file keeps only the path. When the file changes, the user sees the new image. When it is gone, the user sees the path and the reason. So do not show a file of `den.fs.temp`: den deletes it.

### Style

`den.ui.style(style)` changes parts of the look. It wins over the theme of the user, so use it only in an extension that is there to change the look.

| Section | Fields |
|---|---|
| `prompt` | `background`, `color`: the band of each sent prompt |
| `code` | `color`: the text of code blocks |
| `reply` | `time`, `color`: the line after each turn. `time = false` hides it. |
| `tool` | `background`, `color`: the band of each group of tools |

### What you loaded

`den.ui.loaded(kind, names)` tells the user what your extension loaded, such as `den.ui.loaded("snippets", { "greeting", "license" })`. den shows it when a new session starts and after `/reload`, so call it in `session_start`.

Extensions can share a kind. A later call replaces only your own names, and an empty list removes them.

In place of a name you can give `{ name = "greeting", from = path }`. Then den also shows the directory or file `path` when the user opens the list.

## Forms

`den.ui.form(form)` asks the user and returns when the form is over. Only the screen of den shows forms today. ⚠ Never ask for a password, a key or a token: what the user types reaches your extension as plain text. Use a [setting](#settings) of the type `secret`.

`den -p` and subagents have nobody to ask, and an editor (`den acp`) shows no forms. There `den.ui.shows_forms()` is false and `den.ui.form` raises an error. Ask it while your extension loads, and register a tool only when it can work. The answer stays the same while den runs.

This extension lets the model ask where to deploy. It is `deploy/extension.json`:

```json
{ "name": "deploy", "description": "Tool: asks the user where to deploy" }
```

`deploy/init.lua`:

```lua
local question = {
  id = "target",
  prompt = "Where should this version go?",
  options = {
    { value = "staging", label = "Staging", description = "Only the team sees it", recommended = true },
    { value = "production", label = "Production" },
  },
}

if den.ui.shows_forms() then
  den.tool({
    name = "deploy_target",
    description = "Ask the user where to deploy. Call it before each deploy.",
    parameters = { type = "object" },
    run = function()
      local result = den.ui.form({ title = "Deploy", questions = { question } })
      if result.action ~= "submit" then return "The user gave no answer. Do not deploy." end
      local answer = result.answers.target
      if not answer then return "The user left the question open. Do not deploy." end
      if answer.own and answer.own.text then return "The user wrote: " .. answer.own.text end
      return "The user chose: " .. (answer.values[1] or "nothing")
    end,
  })
end
```

`deploy/test/deploy_test.lua`:

```lua
local test = require("den.test")

test("gives the choice to the model", { forms = true }, function()
  test.answers({ { answers = { target = { values = { "staging" } } } }, { action = "decline" } })
  test.equal(test.tool("deploy_target").content, "The user chose: staging")
  test.equal(test.tool("deploy_target").content, "The user gave no answer. Do not deploy.")
end)
```

A form has an optional `title` and a list of `questions`.

| Field of a question | Meaning |
|---|---|
| `id` | Required. The answer has it. |
| `prompt` | Required. The question, in one or more lines. |
| `label` | A short name for the question |
| `multiple` | `true`: the user can choose several options |
| `options` | Required: at least one |

| Field of an option | Meaning |
|---|---|
| `value` | Required. The answer has it. |
| `label` | What the user sees. Default: the value. |
| `description` | What the choice means |
| `recommended` | `true` marks the option. The user still has to choose. |
| `preview` | `{text, image}`: what the user sees beside the option, such as a drawing. See [Previews](#previews). |

The screen of den shows a page for each question, with the `label` as its name, and then a review of all answers. It offers an answer in the user's own words and notes for every question, so you need no option such as "Other".

`den.ui.form` returns a table with an `action`:

| `action` | What happened |
|---|---|
| `"submit"` | The user sent the form. `answers` has an answer for each question that the user answered, by the `id` of the question. `clarify` is true when the user wants an explanation first. |
| `"decline"` | The user does not answer. Go on without the answer. |
| `"cancel"` | The user closed the form, which also stops the turn. `closed` is true when den closed it, and `reason` says why. |

| `reason` | Why den closed the form |
|---|---|
| `"cancelled"` | The turn of the form was cancelled. The user does not want to answer now, so do not ask again by yourself. |
| `"reload"` | The user ran `/reload`, or changed a setting. |
| `"session"` | The user went to another session or to another point of `/tree`. |
| `"exit"` | den closes, also when that stops a turn. |

| Field of an answer | Meaning |
|---|---|
| `values` | The list of the chosen options. It can be empty. |
| `own` | The answer in the user's own words. A client can offer this for every question, so always read it. |
| `note` | A note to the question |
| `option_notes` | Notes to options, by the `value` of the option. The user can write one to an option without choosing it. |

`own` and each note are a table `{text, images}`. One of the two can be missing. Each image is `{path, mark}`, in the order of the text. `mark` is the part of `text` that stands for the image, such as `[Image #1]`. It is missing when there is no such part.

den refuses an answer with an image that is gone, larger than 50 MB or no image, and the form stays open. To show the images to the model, give each path to `den.fs.image` and put what it returns into the `images` of your [result](#tools). Use `pcall`: the file can be gone by then, or den cannot decode it. Say in the text which question each image belongs to, because the model gets the images after the text.

These rules hold for forms:

- A form that opens during a turn belongs to that turn. When the turn is cancelled, den closes the form.
- den closes every open form at `/reload`, at the exit, and when the user goes to another session or another point of `/tree`.
- ⚠ den waits for a `session_start` handler. So ask inside `den.task` there, or den cannot start.

### Previews

The `preview` of an option shows while the option has the mark, such as `preview = { text = "The menu at the left", image = "shots/menu.png" }`. Give one to each option that the user should compare.

- `text` is required. It shows as it is, in a fixed grid, so a drawing keeps its shape. Only a line that is too long wraps. The user scrolls a long text with `d` and `u`, or with the mouse wheel.
- `image` is the path of a PNG, JPEG, GIF or WebP file. den draws it in Ghostty and kitty. Another terminal shows a link to the file and the `text` under it. A client without images shows only the `text`.
- An `image` needs the capability `fs`, or `fs:cwd` for a file in the working directory, because den reads the file for you. A `text` needs none.
- den raises no error for an image that is gone: the user sees the reason and the `text`. To tell the model of a wrong path, call `den.fs.image` before you open the form.
- For a text file, read its start with `den.fs.read` and `max_bytes`, and give that as the `text`. The user then sees what was in the file when you asked.

### Forms in the background

With the option `background`, `den.ui.form` returns at once, and the agent can go on. den calls your function with the result when the form is over.

This extension asks for a name with `/rename`. The form comes back after a restart, and the model gets the answer once. It is `rename/extension.json`:

```json
{ "name": "rename", "description": "/rename asks for a new name, and the work goes on", "capabilities": ["prompt"] }
```

`rename/init.lua`:

```lua
local question = { id = "name", prompt = "What is the new name?", options = { { value = "cabin" }, { value = "lodge" } } }

local function send(text, starts_turn)
  den.prompt(text, { record = { state = "sent" }, starts_turn = starts_turn })
end

local function ask()
  den.ui.form({ questions = { question } }, { background = function(result)
    if result.closed then return end
    local answer = result.answers and result.answers.name or { values = {} }
    local text = "New name: " .. (answer.values[1] or answer.own and answer.own.text or "no answer")
    den.record({ state = "answered", text = text })
    send(text, result.action == "submit")
  end })
end

local function restore(event)
  local last = event.records[#event.records] or {}
  if last.state == "open" then ask() end
  if last.state == "answered" then send(last.text, event.reloaded == true) end
end

if den.ui.shows_forms({ background = true }) then
  den.on("session_start", restore)
  den.on("branch", restore)
  den.command("rename", function()
    den.record({ state = "open" })
    ask()
  end)
end
```

`rename/test/rename_test.lua`:

```lua
local test = require("den.test")

test("asks again after a reload, and sends the answer once", { forms = true }, function()
  test.command("rename")
  test.command("reload")
  test.equal(#test.messages("form"), 2)
  test.replies({ { text = "Nice." } })
  test.answers({ { answers = { name = { values = { "lodge" } } } } })
  test.wait(function() return test.messages("turn_end")[1] end)
  test.command("reload")
  test.equal(#test.messages("form"), 2)
  test.equal(#test.messages("prompt"), 1)
  test.equal(test.messages("prompt")[1].text, "New name: lodge")
end)
```

In the screen of den, a row above the input says that a question waits. The user presses Alt+A to answer.

These rules hold for forms in the background:

- No turn waits for the form. A cancelled turn leaves it open, and `"cancel"` ends only the form.
- Not every client shows them. Ask `den.ui.shows_forms({ background = true })` while your extension loads. Without them, the call raises an error.
- den closes the form at `/reload`, at the exit and when the user goes to another session. The function then gets `closed = true` and the `reason`. Open the form again in `session_start` and `branch`, as `restore` does here.
- At the start of den, send the answer with `starts_turn = false`. The terminal can open an old session by itself, and no turn should start then.

## Files

A relative path starts at the working directory. A failed read or write raises an error, so use `pcall` for a file that can be missing.

`den.fs.read` gives the whole file. Use `den.fs.read(path, { max_bytes = 65536 })` for a file that can be very large: you get only its start, and den never cuts a character. A file that is no UTF-8 text raises an error.

### Session files

Read a session file with `den.session.read(path)`, not with `den.fs.read`. A session file holds the images that the model saw, and they can be larger than the memory of your extension. The file of the open session is `<data_dir>/sessions/<session_id>.jsonl`, with the fields of `session_start`.

You get the text of the file: one JSON entry for each line, as den wrote it. Only the `data` of each image is empty. Another den can be writing the file, so the last line can be cut. Decode each line with `pcall`.

### Example

This extension gives the model your `TODO.md`. It is `todo/extension.json`:

```json
{ "name": "todo", "description": "Tells the model what is in TODO.md", "capabilities": ["fs:cwd"] }
```

`todo/init.lua`:

```lua
den.on("before_turn", function(event)
  local found, text = pcall(den.fs.read, "TODO.md")
  local tasks = found and "The open tasks of the user:\n" .. text or "The user has no TODO.md."
  if tasks ~= event.sent[#event.sent] then return { message = tasks } end
end, { preview = true })
```

`todo/test/todo_test.lua`:

```lua
local test = require("den.test")

test("adds the tasks", { files = { ["TODO.md"] = "- Buy milk" } }, function()
  test.equal(test.event("before_turn", { prompt = "hi", sent = {} }).messages, { "The open tasks of the user:\n- Buy milk" })
end)

test("says that there is no file", function()
  test.equal(test.event("before_turn", { prompt = "hi", sent = {} }).messages, { "The user has no TODO.md." })
end)

test("stays in the working directory", function()
  test.fails(function() den.fs.read("../secret.txt") end, "is outside the working directory")
end)
```

`den.fs.temp` is for text that a program must read from a file, such as a long prompt. den deletes the file at `/reload` and when den ends.

## Processes

`den.proc.spawn` starts a program without a shell and returns a process `p`.

| Field | Meaning |
|---|---|
| `cmd` | Required: the program |
| `args` | A list. den quotes nothing and expands nothing. |
| `cwd` | Default: the working directory |
| `env` | Variables to add or replace. `den.json.null` removes one. |
| `timeout` | Milliseconds. den then kills the process. |
| `lines` | `true`: each event is one line, without its line end |
| `background` | `true`: a cancel of the turn does not kill it. `/reload` and the exit of den do. |

| Method | What it does |
|---|---|
| `p:read()` | Waits for the next event: `{stream, data}`, and at the end `{exit, killed, timed_out}`. `stream` is `"stdout"` or `"stderr"`. |
| `p:collect()` | Reads to the end and returns the text of stdout, the text of stderr and the last event |
| `p:write(data)` | Writes to stdin |
| `p:close_stdin()` | Ends stdin. Do it at once for a program that could wait for input. |
| `p:kill()` | Kills the process and its children |
| `p:wait()` | Waits for the exit and returns the last event, without the output |

`p.id` and `p.pid` are numbers.

⚠ den forgets a process when it ends, with all output that you did not read. Every later call on it raises an error.

So start to read right after `spawn`, and do nothing slow between two reads. Use `p:wait()` only when you do not need the output.

This extension has a tool that streams its output, and a widget that shows the branch. It is `repo/extension.json`:

```json
{ "name": "repo", "description": "Tool: the last commits; widget: the branch", "capabilities": ["proc"] }
```

And `repo/init.lua`:

```lua
den.tool({
  name = "git_log",
  description = "Show the last commits of the repository, one per line",
  parameters = {
    type = "object",
    properties = { count = { type = "integer", description = "How many commits (default 10)" } },
  },
  run = function(input, call)
    local p = den.proc.spawn({
      cmd = "git",
      args = { "log", "--oneline", "-n", input.count or 10 },
      timeout = 10000,
      lines = true,
    })
    p:close_stdin()
    local lines = {}
    while true do
      local event = p:read()
      if event.exit then return { content = table.concat(lines, "\n"), is_error = event.exit ~= 0 } end
      lines[#lines + 1] = event.data
      call.output(event.data .. "\n")
    end
  end,
})

local function show_branch()
  local p = den.proc.spawn({ cmd = "git", args = { "branch", "--show-current" }, timeout = 10000, background = true })
  p:close_stdin()
  local out, _, last = p:collect()
  local rows = {}
  if last.exit == 0 then rows[1] = { mark = "*", color = "info", label = out:match("[^\r\n]*") } end
  den.ui.widget("branch", { title = "Branch", rows = rows })
end

den.on("session_start", show_branch)
den.on("stop", show_branch)
```

On Windows, programs such as `npm` are `.cmd` files. `den.proc.which("npm")` finds the full path.

## HTTP

`den.http(request)` sends a request and returns `{status, body}`. Every status is a result. A network error and the timeout raise an error.

| Field of the request | Meaning |
|---|---|
| `url` | Required: `http` or `https` |
| `method` | Default: `"GET"` |
| `headers` | A table |
| `body` | A text, or a table that goes as JSON |
| `timeout` | Milliseconds for the whole request. Default: 30000. |

`den.http.open(request)` takes the same fields. In place of `timeout`, it can take `idle_timeout`: the milliseconds without any data after which den ends the request. Use it for a stream that can be long, such as the reply of a model. It returns when the headers are there: `{status, headers}`, with the names of the headers in lower case.

| Method | What it does |
|---|---|
| `response:read()` | The next piece of the body, or nil at the end. It never cuts a character. |
| `response:close()` | Ends the request |

To send an image of the conversation, write `den-image:<id>` where the JSON body needs the base64 text. This marker must be a whole JSON string, or the end of a data URL after `;base64,`. `den.http.open` puts the bytes there, but `den.http` does not.

`den.http.serve({handler = fn})` starts a web server on `127.0.0.1` and returns `{url, close}`. The `url` has a secret part. den answers 404 to requests without it, and to those that a web page in a browser sends to another origin.

The handler runs once for each request, with a `request` that has `method`, `path`, `query`, `headers` and `body`.

| Method | What it does |
|---|---|
| `request:respond({status, headers})` | Sends the start of the answer. Call it once, first. |
| `request:write(text)` | Sends a piece of the body. It raises an error when the client is gone. |
| `request:finish()` | Ends the answer. den does it too when the handler returns. |
| `server:close()` | Stops the server and its connections |

This example has both sides: a server, and a client that reads its stream. It is `numbers/extension.json`:

```json
{ "name": "numbers", "description": "Streams numbers to itself", "capabilities": ["http", "http.serve"] }
```

And `numbers/init.lua`:

```lua
local sse = require("den.sse")

local function serve_numbers(request)
  request:respond({ status = 200, headers = { ["content-type"] = "text/event-stream" } })
  for i = 1, 3 do request:write("data: " .. i .. "\n\n") end
  request:finish()
end

local function read_events(url)
  local response = den.http.open({ url = url, timeout = 5000 })
  if response.status ~= 200 then
    response:close()
    error("numbers: status " .. response.status, 0)
  end
  local events, reader = {}, sse.reader()
  local chunk = response:read()
  while chunk do
    for _, data in ipairs(reader(chunk)) do events[#events + 1] = data end
    chunk = response:read()
  end
  return events
end

den.command("numbers", function()
  local server = den.http.serve({ handler = serve_numbers })
  local ok, events = pcall(read_events, server.url .. "/stream")
  server:close()
  if not ok then error(events, 0) end
  return table.concat(events, ", ")
end)
```

## Modules

`require("text.title")` runs `text/title.lua` beside `init.lua` and returns its value. A dot stands for a subdirectory. These rules hold for modules:

- A module runs once, with the capabilities of the extension.
- den reads all Lua files when it loads the extension. A change counts after `/reload`.
- `require` needs no capability.
- den does not see files and directories with a further dot in the name, such as `.git` or `a.b.lua`. It does not follow links to directories or to files outside of the extension. It keeps `test/` for [tests](#tests).

This extension has a module of its own, and uses one of den. It is `title/extension.json`:

```json
{ "name": "title", "description": "Command: writes a text as a title" }
```

`title/text/title.lua`:

```lua
local title = {}

function title.of(text)
  return (text:gsub("(%a)(%w*)", function(first, rest) return first:upper() .. rest end))
end

return title
```

`title/init.lua`:

```lua
local cut = require("den.text")
local title = require("text.title")

den.command("title", function(text) return title.of(cut.chars(text, 60)) end,
  { argument = { name = "text", description = "What to write as a title" } })
```

### The modules of den

den ships these modules for every extension. The prefix `den.` is theirs: a file of yours cannot replace one. When a module is missing, the error says to update den.

| Module | Function | What it does |
|---|---|---|
| `den.paths` | `paths.join(first, ...)` | Joins the parts of a path. It also works in a callback of `gsub`. |
| | `paths.home()` | The home directory, or nil. Needs `env`. |
| | `paths.den()` | `~/.den`, or nil. Needs `env`. The running den can use another directory: see `data_dir` in `session_start`. |
| | `paths.agents()` | `~/.agents`, or nil: the directory that agent tools share. Needs `env`. |
| | `paths.separator` | `"\\"` on Windows, else `"/"` |
| `den.text` | `text.head(s, max)` | The start of a text, at most `max` bytes. It never cuts a character. |
| | `text.tail(s, max)` | The end, at most `max` bytes |
| | `text.chars(s, n)` | The first `n` characters |
| `den.sse` | `sse.reader()` | Returns a function for one stream of server-sent events. Give it each chunk. It returns a list with the data of each complete event. |
| `den.frontmatter` | `frontmatter.parse(text)` | Returns the fields between the `---` lines of a Markdown file as texts, and the text after them. Nil without such fields. |
| `den.mask` | `mask.hide(text, secrets, mark)` | Replaces each text of the list `secrets` with `mark` (default `"[redacted]"`) |

## Collections

A collection is one directory or repository with several extensions. They can share modules. `collection.json` at its root names their directories. This is `tools/collection.json`:

```json
{ "extensions": ["loud", "quiet"] }
```

Shared modules are in `lib/`. This is `tools/lib/clean.lua`:

```lua
return function(text) return (text:gsub("%s+", " ")) end
```

Each extension has its own manifest and its own capabilities. `tools/loud/extension.json`:

```json
{ "name": "loud", "description": "Command: capital letters" }
```

`tools/loud/init.lua`:

```lua
local clean = require("clean")
den.command("loud", function(text) return clean(text):upper() end,
  { argument = { name = "text", description = "What to write in capital letters" } })
```

`tools/quiet/extension.json`:

```json
{ "name": "quiet", "description": "Command: small letters" }
```

`tools/quiet/init.lua`:

```lua
local clean = require("clean")
den.command("quiet", function(text) return clean(text):lower() end,
  { argument = { name = "text", description = "What to write in small letters" } })
```

These rules hold for collections:

- `require` looks in the extension first, then in `lib/`.
- Each extension gets its own copy of a shared module. They share code, not state.
- A name in `collection.json` is a plain directory: letters, digits, `-` and `_`. It cannot be a path, a link or `lib`.
- An extension cannot load a module of another extension.

In the root of a collection, `den new <name>` makes one more extension. It does not change `collection.json`, so add the name there.

`den --extension ./tools/loud` loads one extension with the shared modules. `den test ./tools` runs the tests of all.

## Tests

`den test <directory>` runs each `test/**/*_test.lua` of an extension or of a collection. It ends with exit code 1 when a test fails or there is none, so your continuous integration (CI) can use it. These rules hold for tests:

- Each test has a new den, home directory and working directory. It never touches your data.
- Only your extension and the provider `echo` load. `bash`, `read` and the other tools are missing.
- A test runs beside the extension, in a Lua state of its own, with the same capabilities. It cannot see the variables of the extension.
- Other files in `test/` are helpers: `require("test.helper")`.
- den runs the file once more to find the tests. So names are unique in a file, and the top of the file can use only what works [while loading](#functions-and-capabilities).

`test(name, run)` or `test(name, options, run)` defines a test. All options are optional:

| Option | Meaning |
|---|---|
| `files` | Files that exist before the extension loads: `{["a.txt"] = "text"}`. `~/` is the home directory, and `~/.den` the data directory. |
| `env` | Variables. `den.json.null` removes one, such as `HOME`. |
| `settings` | Values of your settings, also of secrets |
| `interactive` | `true`: as in den with its screen. Default: as in `den -p`. |
| `forms` | `true`: the client can show [forms](#forms), as den with its screen. Default: as in `den -p`. |
| `terminal` | Whether den owns the terminal. Default: the value of `interactive`. Set `false` beside `interactive = true` to test a den that someone drives without a terminal. |
| `provider` | Who answers. Default: `"echo"`. |
| `timeout` | Milliseconds. Default: 30000. |

`den.test` has these functions:

| Function | What it does |
|---|---|
| `test.tool(name, input)` | Calls a tool and returns `{content, is_error, images}`. No event handler runs for this call. Handlers run for the [calls that the tool makes](#calls-of-other-tools). |
| `test.event(name, data)` | Sends an event to your handlers and returns what their answers combine to. den adds nothing to `data`. |
| `test.command(name, args)` | Runs a command and returns its text, or its [list](#lists) as data: `{title, empty, rows, actions}`. There the id of a row is a text, and each of its `values` is `{text, color}`. `args` is what the user types after the name, such as `"remove Ada"`. The commands of den work too, such as `"reload"`. Raises when it fails, also for an argument that it does not accept. |
| `test.action(name, key, id)` | Runs an action of the list that `test.command(name)` gave last, on the row with this id. Returns its text or nil, and the list after it. Raises when it fails. |
| `test.replies(list)` | Adds replies of the model, one for each call: `{text, thinking, tool_calls, usage}` |
| `test.answers(list)` | Adds answers to [forms](#forms), one for each form in the order in which they open: `{action, answers, clarify}`, as `den.ui.form` returns them. The default of `action` is `"submit"`. `{reason = "cancelled"}` cancels the turn in place of an answer, for a form that opens in `test.prompt`. It needs the option `forms`. |
| `test.prompt(text)` | Sends a prompt, waits for the end of the turn and returns the last text of the model. Raises when the turn fails, or a handler in it, such as `before_turn`. `stop` handlers run after the turn: use `test.event`. |
| `test.messages(type)` | What den sent to its client, such as `"status"`, `"widget"`, `"prompt"` or `"error"`. [protocol.dart](https://github.com/saifymatteo/den/blob/main/lib/src/core/protocol.dart) lists all. |
| `test.write(path, text)` | Writes a file |
| `test.read(path)` | The text of a file, or nil |
| `test.wait(check)` | Calls `check` until it returns a value, for at most 5 seconds |
| `test.equal(actual, expected)` | Checks that two values are equal, tables by their content |
| `test.contains(text, part)` | Checks that a text has a part |
| `test.fails(run, part)` | Checks that a function raises an error with `part` in its message. Returns the message. |

`test.event` returns:

- for `prompt`: `{text, notes, received}`
- for `before_turn`: `{system, messages}`. `system` is the text for the system prompt, or nil. `messages` is the list of the messages.
- for `before_reply`: the list of the messages
- for `deferred_tools`: the list of the notes
- for `before_compact`: `{summary, keep}`, `false`, or nil
- for `tool_call`: the reason of the block, or nil
- for `tool_output` and `compact`: the text
- for `tool_result`: the result
- for all others: nil

A test cannot press a key or see the screen. This is `guard/test/guard_test.lua`, for the extension of [Events](#events):

```lua
local test = require("den.test")

local function push() return test.event("tool_call", { id = "1", name = "bash", input = { command = "git push" } }) end

test("blocks a push and counts it, also after a reload", function()
  test.equal(push(), "only the user may push")
  test.command("reload")
  push()
  test.equal(test.command("guard"), "2 blocked")
end)

test("lets the rest through", function()
  test.equal(test.event("tool_call", { id = "1", name = "bash", input = { command = "git status" } }), nil)
end)
```

## Editor types

With types, an editor completes `den.` and marks mistakes. They work in each editor that uses the [Lua language server](https://luals.github.io).

`den new` writes them into `.types/` of the extension, or of the root of the collection. Open that directory in your editor. den never loads `.types/`, because of the dot in its name.

`den new` also turns off the libraries that den does not have, in `shout/.luarc.json`:

```json
{
  "runtime.version": "Lua 5.4",
  "runtime.builtin": { "io": "disable", "os": "disable", "debug": "disable", "package": "disable" }
}
```

An update of den does not change your types. To get the new types, take those of a fresh extension. Run this in the directory that has `shout`:

```bash
den new fresh
rm -r shout/.types
mv fresh/.types shout/
rm -r fresh
```

This also gives types to an extension that has none: leave out the second line, and move `fresh/.luarc.json` too. For a collection, run it beside the collection, with the name of its directory in place of `shout`.

## Publish

Other people install your extension from a git repository:

1. Put the extension into a git repository, with `extension.json` or `collection.json` at its root.

2. Set a `version` in `extension.json`, such as `"1.2.0"`.

3. Write a `CHANGELOG.md` beside `extension.json`. Start the part of each version with a heading such as `## [1.2.0]`. den shows the new parts after an update.

4. Tell your users the command:

   ```bash
   den install git:github.com/user/repo
   ```

   A tag, a branch or a commit can follow, as in `git:github.com/user/repo@v1`. For a collection, names can follow, to install only those.

`den update <name>` gets the newest commit. When an update needs a new capability, den asks the user first. The extensions that the user installed from the same source of a collection update together. When the user refuses, all of them stay as they are.

## When den changes

den deprecates a function or a module before it removes it:

1. It still works, and gives a notice. The [changelog](https://github.com/saifymatteo/den/blob/main/CHANGELOG.md) names it and what replaces it, in a line with the words "For extension authors".
2. A later release removes it. There is no fixed time.

So read these lines when you update den, and run `den test` on your extension. Nothing is deprecated today.

An extension that needs a newer den fails to load there. The error names the module or the capability that is missing. A function that is missing is nil, so you can check for it: `if den.new_function then`.
